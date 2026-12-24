import Foundation

public struct ChangeError: LocalizedError, Equatable {
    public var errorDescription: String?
    public init(_ m: String) { errorDescription = m }
}

/// One exercise as Claude writes it.
public struct ExercisePrescription: Codable, Equatable, Sendable {
    public var name: String
    public var sets: Int
    public var reps_low: Int
    public var reps_high: Int
    public var seconds: Int
    public var rest_seconds: Int
    /// Nil leaves the weight to the app.
    public var weight_lb: Double?
    public init(name: String, sets: Int, reps_low: Int, reps_high: Int, seconds: Int = 0, rest_seconds: Int = 90, weight_lb: Double? = nil) {
        self.name = name; self.sets = sets; self.reps_low = reps_low; self.reps_high = reps_high
        self.seconds = seconds; self.rest_seconds = rest_seconds; self.weight_lb = weight_lb
    }

    public func item(name known: String? = nil, kind: ExerciseKind? = nil) -> PlanDraft.Item {
        let timed = seconds > 0, high = max(1, reps_high), name = known ?? name
        let guess = kind ?? .guess(name)
        return .init(name: name, kind: timed ? .timed : guess == .timed ? .bodyweight : guess,
                     reps: Array(repeating: timed ? 1 : high, count: min(max(1, sets), 20)),
                     repsLow: !timed && reps_low > 0 && reps_low < high ? reps_low : nil,
                     seconds: max(0, seconds), rest: min(max(0, rest_seconds), 600))
    }

    func check() throws {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { throw ChangeError("Every exercise needs a name.") }
        if !(1...10).contains(sets) { throw ChangeError("\(name): sets must be 1 to 10.") }
        if seconds <= 0, !(1...100).contains(reps_high) { throw ChangeError("\(name): give reps, or seconds for timed work.") }
        if let w = weight_lb, !(0...1000).contains(w) { throw ChangeError("\(name): weight_lb is out of range.") }
    }

    public static func schema(weight: Bool) -> JSONValue {
        var p: [String: JSONValue] = [
            "name": ["type": "string"], "sets": ["type": "integer"], "reps_low": ["type": "integer"],
            "reps_high": ["type": "integer"], "seconds": ["type": "integer"], "rest_seconds": ["type": "integer"],
        ]
        if weight { p["weight_lb"] = ["anyOf": [["type": "number"], ["type": "null"]]] }
        return ["type": "object", "additionalProperties": false,
                "required": .array(p.keys.sorted().map { .string($0) }), "properties": .object(p)]
    }
}

/// Matches Claude's exercise names to the ones already in the log, so history carries over.
public typealias ResolveExercise = (String) -> (name: String, kind: ExerciseKind?)

public struct DayChange: Codable, Sendable {
    public var day: String
    public var exercises: [ExercisePrescription]
    public init(day: String, exercises: [ExercisePrescription]) { self.day = day; self.exercises = exercises }
}

extension PlanDraft {
    /// Replaces whole days by name, adds days with new names, and leaves every other day alone.
    public func changing(_ changes: [DayChange], removing: [String] = [], resolve: ResolveExercise) throws -> PlanDraft {
        var out = self
        func index(_ name: String) -> Int? { out.days.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
        for name in removing {
            guard let i = index(name) else { throw ChangeError("There is no day called \(name).") }
            out.days.remove(at: i)
        }
        for c in changes {
            if c.exercises.isEmpty { throw ChangeError("\(c.day) has no exercises. Use remove_days to delete a day.") }
            try c.exercises.forEach { try $0.check() }
            let items = c.exercises.map { e in let r = resolve(e.name); return e.item(name: r.name, kind: r.kind) }
            if let i = index(c.day) { out.days[i].items = items } else { out.days.append(.init(name: c.day, items: items)) }
        }
        if out.days.isEmpty { throw ChangeError("The plan needs at least one day.") }
        if out == self { throw ChangeError("That is the same as the current plan.") }
        return out
    }
}

extension PlanDraft.Item {
    public var targetText: String {
        if kind == .timed { return "\(reps.count) × \(seconds)s" }
        if let low = repsLow, let high = reps.first { return "\(reps.count) × \(low)–\(high)" }
        guard let first = reps.first else { return "" }
        return Set(reps).count == 1 ? "\(reps.count) × \(first)" : "\(reps.count) × " + reps.map(String.init).joined(separator: ", ")
    }
}

/// A workout in progress, as plain data.
public struct WorkoutDraft: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable {
        public var record: SetRecord
        public var done: Bool
        public init(record: SetRecord, done: Bool) { self.record = record; self.done = done }
    }
    public struct Entry: Codable, Equatable, Sendable {
        public var item: PlanDraft.Item
        public var note: String
        public var rows: [Row]
        public init(item: PlanDraft.Item, note: String = "", rows: [Row]) { self.item = item; self.note = note; self.rows = rows }
        public var done: [Row] { rows.filter(\.done) }
        public var left: [Row] { rows.filter { !$0.done } }
        public var text: String {
            var parts: [String] = []
            if !done.isEmpty { parts.append("\(done.count) done") }
            if let first = left.first?.record {
                let same = left.allSatisfy { $0.record == first }
                let amount = item.kind == .timed ? "\(first.seconds)s" : same ? "\(first.reps)" : left.map { "\($0.record.reps)" }.joined(separator: ", ")
                let weights = Set(left.map(\.record.weight)), top = weights.max() ?? 0
                parts.append("\(left.count) × \(amount)" + (top > 0 ? " at \(weights.count > 1 ? "up to " : "")\(ProgressionAdvisor.format(top)) lb" : ""))
            }
            return parts.joined(separator: ", then ")
        }
    }
    public var entries: [Entry]
    public var notes: String
    public init(entries: [Entry], notes: String) { self.entries = entries; self.notes = notes }

    /// Swaps in a new list for the work still to do. Finished sets are never touched.
    public func revised(_ remaining: [ExercisePrescription], reason: String, resolve: ResolveExercise,
                        suggest: (PlanDraft.Item) -> [SetRecord]) throws -> WorkoutDraft {
        try remaining.forEach { try $0.check() }
        var old = entries, list: [Entry] = []
        for p in remaining {
            let r = resolve(p.name)
            func same(_ e: Entry) -> Bool { [r.name, p.name].contains { $0.caseInsensitiveCompare(e.item.name) == .orderedSame } }
            guard let i = old.firstIndex(where: same) else {
                let item = p.item(name: r.name, kind: r.kind)
                // With a weight from Claude, history no longer says what reps to expect, so start at the low end.
                let start = p.weight_lb.map { [SetRecord(weight: $0, reps: item.repsLow ?? item.reps[0], seconds: item.seconds)] }
                list.append(Entry(item: item, rows: Self.fill(item, from: start ?? suggest(item), weight: p.weight_lb)))
                continue
            }
            var e = old.remove(at: i)
            let item = p.item(name: e.item.name, kind: e.item.kind)
            let done = e.done, left = e.left.map(\.record)
            let unchanged = left.count == item.reps.count && item.repsLow == e.item.repsLow && item.reps.first == e.item.reps.last
                && (item.kind != .timed || item.seconds == e.item.seconds) && p.weight_lb.map { w in left.allSatisfy { $0.weight == w } } ?? true
            if !unchanged {
                let sameReps = item.repsLow == e.item.repsLow && item.reps.first == e.item.reps.last && item.kind != .timed
                var base = left.isEmpty ? done.suffix(1).map(\.record) : left
                if !sameReps { base = base.map { SetRecord(weight: $0.weight, reps: item.reps[0], seconds: item.seconds) } }
                e.rows = done + Self.fill(item, from: base.isEmpty ? suggest(item) : base, weight: p.weight_lb)
                e.item.reps = Array(e.item.reps.prefix(done.count)) + item.reps
                e.item.repsLow = item.repsLow; e.item.seconds = item.seconds; e.item.kind = item.kind
            }
            e.item.rest = item.rest
            list.append(e)
        }
        // Dropped exercises keep their finished sets; a note on one with none moves to the workout.
        var notes = [self.notes, "Adjusted: \(reason)"]
        for e in old where e.done.isEmpty && !e.note.isEmpty { notes.append("\(e.item.name): \(e.note)") }
        let finished = old.filter { !$0.done.isEmpty }.map { e in var e = e; e.rows = e.done; return e }
        let out = WorkoutDraft(entries: finished + list, notes: notes.filter { !$0.isEmpty }.joined(separator: "\n"))
        if out.entries.isEmpty { throw ChangeError("That would leave nothing in the workout.") }
        if out.entries == entries { throw ChangeError("That is the same as the current workout.") }
        return out
    }

    private static func fill(_ item: PlanDraft.Item, from base: [SetRecord], weight: Double?) -> [Row] {
        item.reps.indices.map { i in
            var r = i < base.count ? base[i] : base.last ?? SetRecord(reps: item.reps[i], seconds: item.seconds)
            if item.kind == .timed { r.seconds = item.seconds; r.reps = 0 }
            if let weight { r.weight = weight }
            return Row(record: r, done: false)
        }
    }
}

public struct DiffLine: Equatable, Sendable {
    public enum Kind: Sendable { case added, removed, changed, same }
    public var kind: Kind, name: String, before: String, after: String

    public static func lines(_ before: [(name: String, text: String)], _ after: [(name: String, text: String)]) -> [DiffLine] {
        var old = before, out: [DiffLine] = []
        for a in after {
            if let i = old.firstIndex(where: { $0.name == a.name }) {
                let b = old.remove(at: i)
                out.append(.init(kind: b.text == a.text ? .same : .changed, name: a.name, before: b.text, after: a.text))
            } else { out.append(.init(kind: .added, name: a.name, before: "", after: a.text)) }
        }
        return old.map { .init(kind: .removed, name: $0.name, before: $0.text, after: "") } + out
    }
    /// True when exercises found in both lists come in a different order.
    public static func reordered(_ before: [String], _ after: [String]) -> Bool {
        before.filter(after.contains) != after.filter(before.contains)
    }
}

public enum GoalCheck {
    /// Refuses goals that don't add up or go below resting burn.
    public static func check(_ g: Macros, resting: Double) throws {
        guard g.protein >= 0, g.carbs >= 0, g.fat >= 20 else { throw ChangeError("Fat must be at least 20 g, and nothing can be negative.") }
        guard g.calories >= resting, g.calories <= 6000 else { throw ChangeError("Calories must be between \(Int(resting)) (estimated resting burn) and 6000.") }
        let sum = g.protein * 4 + g.carbs * 4 + g.fat * 9
        guard abs(sum - g.calories) <= 0.07 * g.calories else { throw ChangeError("The macros add up to \(Int(sum)) kcal, not \(Int(g.calories)).") }
    }
}

/// Claude's answer to "my elbow hurts" or "this machine is busy" in the middle of a workout.
public struct WorkoutAdjustment: Codable, Sendable {
    public var message: String
    public var remaining: [ExercisePrescription]

    public static let system = """
    You adjust a strength workout while the user is in the gym doing it. They tell you what changed: a machine is busy, something hurts, they are short on time or tired. Weights are in pounds. For exercises named "assisted", the weight is the machine's help, so a lower number is harder.
    Return the full list of work still to do, in order. sets counts only sets not yet done. Finished sets are kept by the app, so never count them again; leave an exercise out to stop doing it. Change only what the feedback calls for and repeat everything else exactly as given.
    Busy equipment: move the exercise later if waiting makes sense, or swap it for one that works the same muscles with different equipment.
    Pain: remove or replace every remaining exercise that loads that joint in a similar way, not just the current one, and prefer lighter, pain-free, controlled options. Never suggest pushing through pain. For sharp or sudden pain, a pop, swelling, numbness, or chest pain, tell them to stop and get medical help, and return only work that is clearly safe, or an empty list.
    Short on time: keep the main lifts and cut accessories or sets first.
    Reuse exercise names from the supplied lists whenever one fits, spelled exactly, so their history carries over. For timed work set seconds and use 0 for both rep fields; otherwise seconds is 0. Set weight_lb only when you want a specific weight, such as going lighter; otherwise null, and the app picks a weight from their history.
    message is one to three short, plain sentences saying what you changed and why.
    """
    public static let schema: JSONValue = [
        "type": "object", "additionalProperties": false, "required": ["message", "remaining"],
        "properties": ["message": ["type": "string"], "remaining": ["type": "array", "items": ExercisePrescription.schema(weight: true)]],
    ]
}
