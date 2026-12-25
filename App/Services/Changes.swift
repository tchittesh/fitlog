import FitnessCore
import Foundation
import SwiftData

/// Turns Claude's exercise names into ones the app already knows.
@MainActor struct ExerciseNames {
    private var known: [String: (name: String, kind: ExerciseKind?)] = [:]
    let logged: [String]
    init(_ context: ModelContext) {
        let entries = (try? context.fetch(FetchDescriptor<ExerciseEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
        var seen = Set<String>()
        logged = entries.filter { $0.workout?.finishedAt != nil }.map(\.name).filter { seen.insert($0).inserted }
        for e in entries where known[Catalog.key(e.name)] == nil { known[Catalog.key(e.name)] = (e.name, e.kind) }
        for c in PlanImporter.catalog where known[Catalog.key(c.name)] == nil { known[Catalog.key(c.name)] = (c.name, c.kind) }
    }
    func resolve(_ name: String) -> (name: String, kind: ExerciseKind?) {
        known[Catalog.key(name)] ?? (name.trimmingCharacters(in: .whitespacesAndNewlines), nil)
    }
}

extension PlanItem {
    var draft: PlanDraft.Item { .init(name: name, kind: kind, reps: reps, repsLow: repsLow, seconds: seconds, rest: rest) }
    func set(_ item: PlanDraft.Item, order: Int) {
        self.order = order; name = item.name; kind = item.kind; reps = item.reps; repsLow = item.repsLow; seconds = item.seconds; rest = item.rest
    }
}

extension Plan {
    static func active(in context: ModelContext) -> Plan? {
        (try? context.fetch(FetchDescriptor<Plan>(predicate: #Predicate { $0.isActive })))?.first
    }
    var draft: PlanDraft {
        PlanDraft(name: name, source: source, days: orderedDays.map { .init(name: $0.name, weekday: $0.weekday, items: $0.orderedItems.map(\.draft)) })
    }
    /// Reuses rows where it can, because a screen may still be showing them.
    func apply(_ draft: PlanDraft, in context: ModelContext) {
        var old = orderedDays
        for (i, d) in draft.days.enumerated() {
            let day: PlanDay
            if let j = old.firstIndex(where: { $0.name == d.name }) { day = old.remove(at: j) } else {
                day = PlanDay(order: i, name: d.name, weekday: d.weekday)
                context.insert(day)
                day.plan = self
            }
            day.order = i; day.weekday = d.weekday
            let rows = day.orderedItems
            for (j, item) in d.items.enumerated() {
                if j < rows.count { rows[j].set(item, order: j) } else {
                    let row = PlanItem(order: j, item: item)
                    context.insert(row)
                    row.day = day
                }
            }
            for row in rows.dropFirst(d.items.count) { context.delete(row) }
        }
        for day in old { context.delete(day) }
        try? context.save()
    }
}

extension Workout {
    static func current(in context: ModelContext) -> Workout? {
        (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.finishedAt == nil })))?.first
    }
    var draft: WorkoutDraft {
        WorkoutDraft(entries: ordered.map { e in
            .init(item: .init(name: e.name, kind: e.kind, reps: e.targetReps, repsLow: e.targetLow, seconds: e.targetSeconds, rest: e.rest),
                  note: e.note, rows: e.ordered.map { .init(record: $0.record, done: $0.done) })
        }, notes: notes)
    }
    func apply(_ draft: WorkoutDraft, in context: ModelContext) {
        var old = ordered
        for (i, d) in draft.entries.enumerated() {
            let e: ExerciseEntry
            if let j = old.firstIndex(where: { $0.name == d.item.name }) { e = old.remove(at: j) } else {
                e = ExerciseEntry(name: d.item.name, kind: d.item.kind, order: i, date: startedAt)
                context.insert(e)
                e.workout = self
            }
            e.order = i; e.kind = d.item.kind; e.targetReps = d.item.reps; e.targetLow = d.item.repsLow
            e.targetSeconds = d.item.seconds; e.rest = d.item.rest; e.note = d.note
            let rows = e.ordered
            for (j, r) in d.rows.enumerated() {
                if j < rows.count {
                    rows[j].order = j; rows[j].weight = r.record.weight; rows[j].reps = r.record.reps; rows[j].seconds = r.record.seconds; rows[j].done = r.done
                } else {
                    let s = SetEntry(order: j, record: r.record, done: r.done)
                    context.insert(s)
                    s.entry = e
                }
            }
            for s in rows.dropFirst(d.rows.count) { context.delete(s) }
        }
        for e in old { context.delete(e) }
        notes = draft.notes
        try? context.save()
    }
    var setsLeft: Int { exercises.reduce(0) { $0 + $1.sets.filter { !$0.done }.count } }
    /// Something would be lost by canceling.
    var hasProgress: Bool { !notes.isEmpty || exercises.contains { !$0.note.isEmpty || $0.sets.contains(where: \.done) } }
    @MainActor func revised(_ remaining: [ExercisePrescription], reason: String, in context: ModelContext) throws -> WorkoutDraft {
        let names = ExerciseNames(context)
        return try draft.revised(remaining, reason: reason, resolve: names.resolve) { item in
            WorkoutBuilder.plannedSets(item, in: context)
        }
    }
}

struct FoodRecord: Codable, Equatable {
    var date: Date
    var meal: String
    var name: String
    var macros: Macros
    init(_ f: FoodEntry) { date = f.date; meal = f.meal; name = f.name; macros = f.macros }
    init(date: Date, meal: String, name: String, macros: Macros) { self.date = date; self.meal = meal; self.name = name; self.macros = macros }
    @MainActor func find(in context: ModelContext) -> FoodEntry? {
        let date = date
        return ((try? context.fetch(FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.date == date }))) ?? []).first { FoodRecord($0) == self }
    }
}

/// A change the coach suggested. Nothing happens until the user applies it.
struct Proposal: Codable, Identifiable {
    enum Status: String, Codable { case pending, applied, dismissed, undone }
    struct Food: Codable { var before: FoodRecord?; var after: FoodRecord?; var photo: Data? }
    enum Change: Codable {
        case plan(before: PlanDraft, after: PlanDraft)
        case workout(before: WorkoutDraft, after: WorkoutDraft)
        case goals(before: Macros, after: Macros)
        case food([Food])
    }
    var id: String
    var summary: String
    var change: Change
    var status = Status.pending

    var title: String {
        switch change {
        case .plan: "Change your plan"
        case .workout: "Change today's workout only"
        case .goals: "Change your daily goals"
        case .food: "Change your food log"
        }
    }

    @MainActor mutating func apply(in context: ModelContext) throws {
        try swap(forward: true, context)
        status = .applied
    }
    @MainActor mutating func undo(in context: ModelContext) throws {
        try swap(forward: false, context)
        status = .undone
    }

    /// Moves from one side to the other, but only if things still look the way the card says.
    @MainActor private mutating func swap(forward: Bool, _ context: ModelContext) throws {
        let stale = ChangeError(forward ? "This has changed since the coach suggested it. Ask again for an up-to-date suggestion."
                                        : "This has been edited since, so it can't be undone automatically.")
        switch change {
        case .plan(let before, let after):
            guard let plan = Plan.active(in: context), plan.draft == (forward ? before : after) else { throw stale }
            plan.apply(forward ? after : before, in: context)
        case .workout(let before, let after):
            guard let w = Workout.current(in: context), w.draft == (forward ? before : after) else { throw stale }
            w.apply(forward ? after : before, in: context)
        case .goals(let before, let after):
            guard Pref.goals == (forward ? before : after) else { throw stale }
            Pref.goals = forward ? after : before
        case .food(var changes):
            // Check them all first, so it is all or nothing.
            for c in changes { if let from = forward ? c.before : c.after, from.find(in: context) == nil { throw stale } }
            for i in changes.indices {
                let from = forward ? changes[i].before : changes[i].after, to = forward ? changes[i].after : changes[i].before
                let row = from.flatMap { $0.find(in: context) }
                switch (row, to) {
                case (let row?, let to?):
                    row.date = to.date; row.meal = to.meal; row.name = to.name
                    row.calories = to.macros.calories; row.protein = to.macros.protein; row.carbs = to.macros.carbs; row.fat = to.macros.fat
                case (let row?, nil): changes[i].photo = row.photo; context.delete(row)
                case (nil, let to?): context.insert(FoodEntry(date: to.date, meal: to.meal, name: to.name, macros: to.macros, photo: changes[i].photo))
                case (nil, nil): break
                }
            }
            change = .food(changes)
            try context.save()
        }
    }
}
