import Foundation

/// Rough daily burn. Every number here is an estimate; `maintenance` checks it against the scale.
public enum Energy {
    public static let kcalPerPound = 3500.0
    /// Below this, a day's food log is probably incomplete.
    public static let completeDay = 800.0

    static func kg(_ pounds: Double) -> Double { pounds * 0.45359237 }

    /// Katch-McArdle, which needs no age or sex.
    public static func resting(pounds: Double, bodyFat: Double) -> Double {
        370 + 21.6 * kg(pounds) * (1 - min(max(bodyFat, 3), 60) / 100)
    }
    /// Resting burn plus digestion and light moving around.
    public static func daily(pounds: Double, bodyFat: Double) -> Double { 1.2 * resting(pounds: pounds, bodyFat: bodyFat) }

    /// The first 2,500 steps are already in `daily`. Pass steps taken outside logged activities.
    public static func steps(_ count: Double, pounds: Double) -> Double {
        max(0, count - 2500) * 0.00072 * 0.6 * kg(pounds)
    }

    /// Calories above resting for runs, volleyball and so on.
    public static func activity(type: String, seconds: Double, meters: Double?, effort: Int?, pounds: Double) -> Double {
        let t = type.lowercased(), kg = kg(pounds), km = (meters ?? 0) / 1000
        if t.contains("run"), km > 0 { return 0.95 * kg * km }
        if t.contains("walk"), km > 0 { return 0.6 * kg * km }
        let met: Double
        if t.contains("volleyball") { met = 2 + 0.4 * Double(effort ?? 6) + (t.contains("beach") ? 2 : 0) }
        else if t.contains("run") { met = 9 } else if t.contains("ride") || t.contains("swim") { met = 6 }
        else if t.contains("hiit") { met = 7 } else if t.contains("hike") { met = 5.3 } else if t.contains("row") { met = 6 }
        else if t.contains("walk") { met = 3.5 } else if t.contains("yoga") { met = 2.5 } else { met = 4 }
        return max(0, met - 1) * kg * min(seconds, 8 * 3600) / 3600
    }

    /// Imported workouts have no length, so time comes from the sets and a real length only adjusts it.
    public static func lifting(sets: Int, elapsed: Double, pounds: Double) -> Double {
        let n = Double(sets)
        let minutes = elapsed > 300 ? min(max(elapsed / 60, n * 1.5), n * 4) : n * 2.5
        return 3 * kg(pounds) * minutes / 60
    }

    /// Pounds per day, by least squares.
    public static func slope(_ weights: [(date: Date, pounds: Double)]) -> Double? {
        guard weights.count > 1 else { return nil }
        let x = weights.map { $0.date.timeIntervalSinceReferenceDate / 86_400 }, n = Double(x.count)
        let mx = x.reduce(0, +) / n, my = weights.reduce(0) { $0 + $1.pounds } / n
        let sxx = x.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        guard sxx > 0 else { return nil }
        return zip(x, weights).reduce(0) { $0 + ($1.0 - mx) * ($1.1.pounds - my) } / sxx
    }

    /// Maintenance worked out from what was eaten and what the scale did, or how far off that is.
    public static func maintenance(weights: [(date: Date, pounds: Double)], eaten: [(date: Date, kcal: Double)]) -> MaintenanceProgress {
        var p = MaintenanceProgress()
        p.weighIns = weights.count
        guard let first = weights.map(\.date).min(), let last = weights.map(\.date).max() else { return p }
        let span = last.timeIntervalSince(first) / 86_400
        p.span = Int(span + 0.01)
        // Gaps in the food log would skew the average, so most days have to be there.
        p.foodDaysNeeded = max(10, Int((0.7 * span).rounded(.up)))
        let used = eaten.filter { $0.date >= first.addingTimeInterval(-86_400) && $0.date <= last && $0.kcal >= completeDay }
        p.foodDays = used.count
        guard p.weighIns >= MaintenanceProgress.weighInsNeeded, p.span >= MaintenanceProgress.spanNeeded, p.foodDays >= p.foodDaysNeeded, let slope = slope(weights) else { return p }
        p.kcal = used.reduce(0) { $0 + $1.kcal } / Double(used.count) - slope * kcalPerPound
        return p
    }

    /// Keeps protein and fat, and lets carbs take up the change.
    public static func goals(maintenance: Double, change: Double, current: Macros) -> Macros {
        let calories = ((maintenance + change) / 10).rounded() * 10
        return Macros(calories: calories, protein: current.protein, carbs: max(0, ((calories - current.protein * 4 - current.fat * 9) / 4).rounded()), fat: current.fat)
    }
}

public struct MaintenanceProgress: Equatable, Sendable {
    public static let weighInsNeeded = 5, spanNeeded = 14
    public var weighIns = 0, span = 0, foodDays = 0, foodDaysNeeded = 10
    /// Set once there is enough of everything.
    public var kcal: Double?
    public init() {}
}

public enum MuscleGroup: String, CaseIterable, Sendable {
    case chest = "Chest", back = "Back", shoulders = "Shoulders", arms = "Arms", core = "Core", glutes = "Glutes and hips", legs = "Legs"

    /// The main muscle worked, from the exercise's name. Nil for stretches and names it can't place.
    public static func guess(_ name: String) -> MuscleGroup? {
        let n = name.lowercased()
        func has(_ words: String...) -> Bool { words.contains(where: n.contains) }
        if has("stretch") { return nil }
        if has("plank", "crunch", "dead bug", "hollow", "pallof", "leg raise", "knee raise", "sit-up", "side bend", "rollout", "air bike", "ab wheel") || n == "abs" { return .core }
        if has("hip thrust", "glute", "pull-through", "pull through", "deadlift", "hip abduct", "good morning", "kickback") && !has("tricep") { return .glutes }
        if has("squat", "leg ", "lunge", "calf", "step-up", "split squat") { return .legs }
        if has("face pull", "rear delt", "reverse fly", "y raise", "pull-apart", "pulldown", "pull-up", "pull up", "chin-up", "chin up", "shrug") { return .back }
        if has("upright row", "lateral raise", "front raise", "shoulder press", "military", "arnold", "overhead press", "external rotation") { return .shoulders }
        if has(" row") || n.hasPrefix("row") { return .back }
        if has("curl", "tricep", "wrist", "farmer", "dead hang", "skull") { return .arms }
        if has("bench", "chest", "fly", "push-up", "push up", "dip") { return .chest }
        return nil
    }

    /// Maps the exercise list's muscle names.
    public init?(muscle: String) {
        switch muscle.lowercased() {
        case "chest": self = .chest
        case "lats", "middle back", "lower back", "traps": self = .back
        case "shoulders": self = .shoulders
        case "biceps", "triceps", "forearms": self = .arms
        case "abdominals": self = .core
        case "glutes", "abductors", "adductors": self = .glutes
        case "quadriceps", "hamstrings", "calves": self = .legs
        default: return nil
        }
    }
}
