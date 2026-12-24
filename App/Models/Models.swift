import FitnessCore
import Foundation
import SwiftData

@Model final class Plan {
    var name: String
    var source: String
    var isActive: Bool
    var createdAt: Date
    @Relationship(deleteRule: .cascade, inverse: \PlanDay.plan) var days: [PlanDay] = []
    var orderedDays: [PlanDay] { days.sorted { $0.order < $1.order } }
    init(name: String, source: String, isActive: Bool = false) {
        self.name = name; self.source = source; self.isActive = isActive; createdAt = .now
    }

    /// Saves a draft and makes it the active plan.
    @discardableResult
    static func add(_ draft: PlanDraft, to context: ModelContext) -> Plan {
        for p in (try? context.fetch(FetchDescriptor<Plan>())) ?? [] { p.isActive = false }
        let plan = Plan(name: draft.name, source: draft.source, isActive: true)
        context.insert(plan)
        for (i, d) in draft.days.enumerated() {
            let day = PlanDay(order: i, name: d.name, weekday: d.weekday)
            day.plan = plan
            context.insert(day)
            for (j, item) in d.items.enumerated() {
                let row = PlanItem(order: j, item: item)
                row.day = day
                context.insert(row)
            }
        }
        try? context.save()
        return plan
    }
}

@Model final class PlanDay {
    var order: Int
    var name: String
    var weekday: Int?
    var plan: Plan?
    @Relationship(deleteRule: .cascade, inverse: \PlanItem.day) var items: [PlanItem] = []
    var orderedItems: [PlanItem] { items.sorted { $0.order < $1.order } }
    init(order: Int, name: String, weekday: Int?) { self.order = order; self.name = name; self.weekday = weekday }
}

@Model final class PlanItem {
    var order: Int
    var name: String
    var kind: ExerciseKind
    var reps: [Int]
    var repsLow: Int?
    var seconds: Int
    var rest: Int
    var day: PlanDay?
    init(order: Int, item: PlanDraft.Item) {
        self.order = order; name = item.name; kind = item.kind; reps = item.reps
        repsLow = item.repsLow; seconds = item.seconds; rest = item.rest
    }
    var targetText: String { draft.targetText }
}

@Model final class Workout {
    var name: String
    var startedAt: Date
    var finishedAt: Date?
    var notes: String = ""
    /// Set on imported workouts, so importing twice adds nothing.
    var importKey: String?
    @Relationship(deleteRule: .cascade, inverse: \ExerciseEntry.workout) var exercises: [ExerciseEntry] = []
    var ordered: [ExerciseEntry] { exercises.sorted { $0.order < $1.order } }
    var volume: Double { exercises.flatMap(\.sets).filter(\.done).reduce(0) { $0 + $1.weight * Double($1.reps) } }
    init(name: String, startedAt: Date = .now, finishedAt: Date? = nil, importKey: String? = nil) {
        self.name = name; self.startedAt = startedAt; self.finishedAt = finishedAt; self.importKey = importKey
    }
}

@Model final class ExerciseEntry {
    var name: String
    var kind: ExerciseKind
    var order: Int
    var date: Date
    var targetReps: [Int]
    /// Lower end of a rep range; where to restart after adding weight.
    var targetLow: Int?
    var targetSeconds: Int
    var rest: Int
    var note: String = ""
    var workout: Workout?
    @Relationship(deleteRule: .cascade, inverse: \SetEntry.entry) var sets: [SetEntry] = []
    var ordered: [SetEntry] { sets.sorted { $0.order < $1.order } }
    var completed: [SetRecord] { ordered.filter(\.done).map(\.record) }
    init(name: String, kind: ExerciseKind, order: Int, date: Date, targetReps: [Int] = [], targetLow: Int? = nil, targetSeconds: Int = 0, rest: Int = 90) {
        self.name = name; self.kind = kind; self.order = order; self.date = date
        self.targetReps = targetReps; self.targetLow = targetLow; self.targetSeconds = targetSeconds; self.rest = rest
    }
}

@Model final class SetEntry {
    var order: Int
    var weight: Double
    var reps: Int
    var seconds: Int
    var done: Bool
    var entry: ExerciseEntry?
    var record: SetRecord { SetRecord(weight: weight, reps: reps, seconds: seconds) }
    init(order: Int, record: SetRecord, done: Bool = false) {
        self.order = order; weight = record.weight; reps = record.reps; seconds = record.seconds; self.done = done
    }
}

/// Runs, volleyball and anything else that isn't sets and reps.
@Model final class Activity {
    enum Source: String, Codable { case manual, strava, health }
    var type: String
    var title: String
    var start: Date
    var seconds: Double
    var meters: Double?
    var heartRate: Double?
    var calories: Double?
    /// How hard it felt, 1 to 10.
    var effort: Int?
    var notes: String = ""
    var source: Source
    var externalID: String?
    init(type: String, title: String, start: Date, seconds: Double, source: Source, externalID: String? = nil) {
        self.type = type; self.title = title; self.start = start; self.seconds = seconds
        self.source = source; self.externalID = externalID
    }
    func overlaps(_ from: Date, _ to: Date) -> Bool { start < to && start.addingTimeInterval(seconds) > from }
    var detail: String {
        var parts = [Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .narrow))]
        if let meters, meters > 0 {
            let miles = meters / 1609.344
            parts.insert(String(format: "%.2f mi", miles), at: 0)
            if type.contains("Run"), miles > 0.1 {
                let pace = Int(seconds / miles)
                parts.append(String(format: "%d:%02d/mi", pace / 60, pace % 60))
            }
        }
        if let heartRate { parts.append("\(Int(heartRate)) bpm") }
        if let effort { parts.append("effort \(effort)/10") }
        return parts.joined(separator: " · ")
    }
}

@Model final class FoodEntry {
    static let meals = ["Breakfast", "Lunch", "Dinner", "Snacks"]
    var date: Date
    var meal: String
    var name: String
    var calories: Double
    var protein: Double
    var carbs: Double
    var fat: Double
    @Attribute(.externalStorage) var photo: Data?
    var macros: Macros { Macros(calories: calories, protein: protein, carbs: carbs, fat: fat) }
    init(date: Date, meal: String, name: String, macros: Macros, photo: Data? = nil) {
        self.date = date; self.meal = meal; self.name = name; self.photo = photo
        calories = macros.calories; protein = macros.protein; carbs = macros.carbs; fat = macros.fat
    }
    static func currentMeal(_ date: Date = .now) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 4..<11: "Breakfast"
        case 11..<16: "Lunch"
        case 17..<22: "Dinner"
        default: "Snacks"
        }
    }
}

enum History {
    /// Completed sessions of one exercise, newest first.
    static func sessions(_ name: String, in context: ModelContext, limit: Int? = nil) -> [ExerciseSession] {
        entries(name, in: context, limit: limit).map { ExerciseSession(date: $0.date, sets: $0.completed) }.filter { !$0.sets.isEmpty }
    }
    static func entries(_ name: String, in context: ModelContext, limit: Int? = nil) -> [ExerciseEntry] {
        var d = FetchDescriptor<ExerciseEntry>(predicate: #Predicate { $0.name == name && $0.workout?.finishedAt != nil },
                                               sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = limit
        return (try? context.fetch(d)) ?? []
    }

    /// Importing again replaces earlier JEFIT imports, so it is safe to repeat and picks up importer fixes.
    static func importJefit(_ text: String, into context: ModelContext) -> (added: Int, updated: Int) {
        let logs = JefitCSV.parse(text)
        let old = Dictionary(((try? context.fetch(FetchDescriptor<Workout>())) ?? []).compactMap { w in w.importKey.map { ($0, w) } },
                             uniquingKeysWith: { a, _ in a })
        var added = 0, updated = 0
        for (day, logs) in Dictionary(grouping: logs, by: { Calendar.current.startOfDay(for: $0.date) }) {
            let key = "jefit-" + day.formatted(.iso8601.year().month().day())
            let w = Workout(name: "JEFIT workout", startedAt: logs[0].date, finishedAt: logs[0].date, importKey: key)
            if let previous = old[key] {
                w.notes = previous.notes
                context.delete(previous)
                updated += 1
            } else { added += 1 }
            context.insert(w)
            for (i, log) in logs.enumerated() {
                let kind: ExerciseKind = log.sets.contains { $0.weight > 0 } ? .weighted : .bodyweight
                let e = ExerciseEntry(name: log.exercise, kind: kind, order: i, date: log.date)
                e.workout = w
                e.note = log.note
                context.insert(e)
                for (j, s) in log.sets.enumerated() {
                    let row = SetEntry(order: j, record: s, done: true)
                    row.entry = e
                    context.insert(row)
                }
            }
        }
        try? context.save()
        return (added, updated)
    }
}
