import Foundation

public enum ExerciseKind: String, Codable, CaseIterable, Sendable {
    case weighted, bodyweight, timed

    /// Best guess from a name; the user can change it in the logger.
    public static func guess(_ name: String) -> ExerciseKind {
        let n = name.lowercased()
        let timed = ["plank", "hold", "wall sit", "hollow", "dead hang", "l-sit", "running", "treadmill", "cycling", "jump rope", "stretch"]
        if timed.contains(where: n.contains) { return .timed }
        let loaded = ["barbell", "dumbbell", "cable", "machine", "weighted", "kettlebell", "ez bar", "ez-bar", "smith", "press-down"]
        if loaded.contains(where: n.contains) { return .weighted }
        let body = ["pull-up", "pull up", "chin-up", "chin up", "push-up", "push up", "dip", "crunch", "sit-up", "leg raise",
                    "knee raise", "air bike", "burpee", "bodyweight", "mountain climber", "rollout", "back extension"]
        if body.contains(where: n.contains) { return .bodyweight }
        return .weighted
    }
}

public enum Assisted {
    /// On assisted machines the number is help, so less of it is progress.
    public static func matches(_ name: String) -> Bool { name.lowercased().contains("assisted") }
}

public enum BodyRegion {
    public static func isLower(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["squat", "deadlift", "leg press", "lunge", "hip thrust", "glute", "calf", "leg curl", "leg extension"]
            .contains(where: n.contains)
    }
}

public struct SetRecord: Codable, Equatable, Sendable {
    public var weight: Double
    public var reps: Int
    public var seconds: Int
    public init(weight: Double = 0, reps: Int = 0, seconds: Int = 0) {
        self.weight = weight; self.reps = reps; self.seconds = seconds
    }
}

public enum OneRepMax {
    /// Epley, the formula JEFIT shows (65 lb x 8 = 82.33).
    public static func epley(weight: Double, reps: Int) -> Double {
        guard weight > 0, reps > 0 else { return 0 }
        return reps == 1 ? weight : weight * (1 + Double(reps) / 30)
    }
}

public struct ExerciseSession: Equatable, Sendable {
    public var date: Date
    public var sets: [SetRecord]
    public init(date: Date, sets: [SetRecord]) { self.date = date; self.sets = sets }
    public var topWeight: Double { sets.map(\.weight).max() ?? 0 }
    public var totalReps: Int { sets.reduce(0) { $0 + $1.reps } }
    public var best1RM: Double { sets.map { OneRepMax.epley(weight: $0.weight, reps: $0.reps) }.max() ?? 0 }
}

public struct Advice: Equatable, Sendable {
    public enum Action: String, Sendable { case firstTime, increase, build, deload, easeBack }
    public var action: Action
    public var headline: String
    public var reason: String
    /// What to prefill in the logger.
    public var sets: [SetRecord]
}

public enum ProgressionAdvisor {
    /// - Parameters:
    ///   - history: newest first, completed sets only.
    ///   - target: goal reps per set (upper end of a range).
    public static func advise(name: String, kind: ExerciseKind, history: [ExerciseSession],
                              target: [Int], low: Int? = nil, targetSeconds: Int = 0, now: Date = .now) -> Advice {
        let history = history.filter { !$0.sets.isEmpty }
        let goal = target.isEmpty ? [10, 10, 10] : target
        let assisted = Assisted.matches(name)
        guard let last = history.first else {
            let seconds = targetSeconds > 0 ? targetSeconds : 30
            return Advice(action: .firstTime, headline: "First time",
                          reason: "Pick a load you could lift for two or three more reps than the target.",
                          sets: goal.map { kind == .timed ? SetRecord(seconds: seconds) : SetRecord(reps: $0) })
        }

        let days = Int(now.timeIntervalSince(last.date) / 86_400)
        if let factor = layoffFactor(days: days) {
            return Advice(action: .easeBack, headline: "Ease back in",
                          reason: assisted ? "It has been \(days) days. Use a bit more help and rebuild."
                              : "It has been \(days) days. Start around \(Int(factor * 100))% of last time and rebuild.",
                          sets: last.sets.map { scale($0, by: assisted ? 1 / factor : factor, kind: kind) })
        }

        switch kind {
        case .timed:
            let goalSeconds = targetSeconds > 0 ? targetSeconds : (last.sets.map(\.seconds).min() ?? 30)
            if last.sets.allSatisfy({ $0.seconds >= goalSeconds }) {
                return Advice(action: .increase, headline: "Add 5 seconds",
                              reason: "You held every set for the full time last session.",
                              sets: last.sets.map { SetRecord(weight: $0.weight, seconds: $0.seconds + 5) })
            }
            return Advice(action: .build, headline: "Aim for \(goalSeconds)s on every set",
                          reason: "Some sets fell short last time.",
                          sets: last.sets.map { SetRecord(weight: $0.weight, seconds: max($0.seconds, goalSeconds)) })

        case .bodyweight, .weighted:
            if hit(last, goal) {
                if kind == .bodyweight && last.topWeight == 0 {
                    return Advice(action: .increase, headline: "Add a rep per set",
                                  reason: "You hit every target rep last session.",
                                  sets: last.sets.map { SetRecord(reps: $0.reps + 1) })
                }
                if assisted {
                    return Advice(action: .increase, headline: "Use 5 lb less help",
                                  reason: "You hit every target rep last session. On this machine, a lower number is harder.",
                                  sets: last.sets.enumerated().map { i, s in
                                      SetRecord(weight: max(0, s.weight - 5), reps: low ?? (i < goal.count ? goal[i] : s.reps))
                                  })
                }
                let step = increment(name: name, weight: last.topWeight)
                return Advice(action: .increase, headline: "Add \(format(step)) lb",
                              reason: "You hit every target rep last session.",
                              sets: last.sets.enumerated().map { i, s in
                                  SetRecord(weight: s.weight + step, reps: low ?? (i < goal.count ? goal[i] : s.reps))
                              })
            }
            // Inside the rep range is progress, not a stall.
            let belowRange = low.map { low in last.sets.contains { $0.reps < low } } ?? true
            if history.count >= 2, belowRange {
                let previous = history[1]
                if kind == .weighted, last.topWeight > 0, previous.topWeight == last.topWeight,
                   !hit(previous, goal), last.totalReps <= previous.totalReps {
                    return Advice(action: .deload, headline: assisted ? "Use about 10% more help" : "Drop about 10%",
                                  reason: "Two sessions at \(format(last.topWeight)) lb without more reps. Reset and build back.",
                                  sets: last.sets.enumerated().map { i, s in
                                      SetRecord(weight: scale(s, by: assisted ? 1.1 : 0.9, kind: kind).weight, reps: i < goal.count ? goal[i] : s.reps)
                                  })
                }
            }
            return Advice(action: .build, headline: kind == .bodyweight && last.topWeight == 0 ? "Aim for one more rep" : assisted ? "Same help, one more rep" : "Same weight, one more rep",
                          reason: "Reach the target reps on every set before adding weight.",
                          sets: last.sets.enumerated().map { i, s in
                              let wanted = i < goal.count ? goal[i] : s.reps
                              return SetRecord(weight: s.weight, reps: s.reps < wanted ? s.reps + 1 : s.reps)
                          })
        }
    }

    static func hit(_ session: ExerciseSession, _ goal: [Int]) -> Bool {
        session.sets.count >= goal.count && zip(session.sets, goal).allSatisfy { $0.reps >= $1 }
    }

    static func layoffFactor(days: Int) -> Double? {
        switch days {
        case ..<29: nil
        case ..<91: 0.9
        case ..<366: 0.75
        default: 0.6
        }
    }

    static func increment(name: String, weight: Double) -> Double {
        if weight < 30 { return 2.5 }
        return BodyRegion.isLower(name) ? 10 : 5
    }

    static func scale(_ s: SetRecord, by factor: Double, kind: ExerciseKind) -> SetRecord {
        switch kind {
        case .timed: return SetRecord(weight: s.weight, seconds: max(5, Int(Double(s.seconds) * factor / 5) * 5))
        case .bodyweight where s.weight == 0: return SetRecord(reps: max(1, Int(Double(s.reps) * factor)))
        default:
            let step = s.weight < 30 ? 2.5 : 5.0
            return SetRecord(weight: (s.weight * factor / step).rounded() * step, reps: s.reps)
        }
    }

    public static func format(_ x: Double) -> String {
        x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x)
    }
}
