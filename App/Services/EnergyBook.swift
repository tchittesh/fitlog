import FitnessCore
import Foundation
import SwiftData

@Model final class WeightEntry {
    var date: Date
    var pounds: Double
    /// Set when it came from the Health app.
    var externalID: String?
    init(date: Date, pounds: Double, externalID: String? = nil) { self.date = date; self.pounds = pounds; self.externalID = externalID }
}

struct DayEnergy: Identifiable, Equatable {
    var date: Date
    var eaten = Macros()
    var daily = 0.0, steps = 0.0, activity = 0.0, lifting = 0.0
    var id: Date { date }
    var burned: Double { daily + steps + activity + lifting }
    /// Nothing logged, or so little that the day is probably incomplete.
    var isComplete: Bool { eaten.calories >= Energy.completeDay }
    /// Negative is a deficit.
    var balance: Double { eaten.calories - burned }
}

/// Food in, estimated burn out, one row per day.
@MainActor struct EnergyBook {
    var days: [DayEnergy] = []
    var weights: [WeightEntry] = []
    var activities: [Activity] = []
    var workouts: [Workout] = []
    static let maintenanceDays = 43
    var maintenance = MaintenanceProgress()
    /// The same, counting today's food as finished.
    var maintenanceTomorrow = MaintenanceProgress()
    var burnEstimate: Double?

    var today: DayEnergy? { days.last }
    /// Finished days with a full food log. Today is left out because it isn't over.
    var complete: [DayEnergy] { days.dropLast().filter(\.isComplete) }

    init() {}
    static func latestWeight(_ context: ModelContext) -> Double {
        var d = FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 1
        return (try? context.fetch(d))?.first?.pounds ?? UserDefaults.standard.double(forKey: Pref.weight)
    }
    init(days count: Int, context: ModelContext, health: HealthService, includeStrava: Bool = true) {
        let cal = Calendar.current, today = cal.startOfDay(for: .now)
        let start = cal.date(byAdding: .day, value: 1 - count, to: today)!
        func fetch<T: PersistentModel>(_ d: FetchDescriptor<T>) -> [T] { (try? context.fetch(d)) ?? [] }
        let allWeights = fetch(FetchDescriptor<WeightEntry>(sortBy: [SortDescriptor(\.date)]))
        weights = allWeights.filter { $0.date >= start }
        activities = fetch(FetchDescriptor<Activity>(predicate: #Predicate { $0.start >= start }, sortBy: [SortDescriptor(\.start)])).filter { includeStrava || $0.source != .strava }
        workouts = fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.startedAt >= start && $0.finishedAt != nil }, sortBy: [SortDescriptor(\.startedAt)]))
        let foods = Dictionary(grouping: fetch(FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.date >= start }))) { cal.startOfDay(for: $0.date) }
        let actsByDay = Dictionary(grouping: activities) { cal.startOfDay(for: $0.start) }
        let liftsByDay = Dictionary(grouping: workouts) { cal.startOfDay(for: $0.startedAt) }
        let stepsByDay = Dictionary(grouping: health.stepBuckets.filter { $0.key >= start }) { cal.startOfDay(for: $0.key) }
        let bodyFat = UserDefaults.standard.double(forKey: Pref.bodyFat)
        var w = 0, pounds = allWeights.first?.pounds ?? UserDefaults.standard.double(forKey: Pref.weight)

        for i in 0..<count {
            let day = cal.date(byAdding: .day, value: i, to: start)!, next = cal.date(byAdding: .day, value: 1, to: day)!
            while w < allWeights.count, allWeights[w].date < next { pounds = allWeights[w].pounds; w += 1 }
            var d = DayEnergy(date: day)
            d.eaten = (foods[day] ?? []).reduce(Macros()) { $0 + $1.macros }
            d.daily = Energy.daily(pounds: pounds, bodyFat: bodyFat)
            for lift in liftsByDay[day] ?? [] {
                let sets = lift.exercises.reduce(0) { $0 + $1.sets.filter(\.done).count }
                d.lifting += Energy.lifting(sets: sets, elapsed: lift.finishedAt!.timeIntervalSince(lift.startedAt), pounds: pounds)
            }
            // One session recorded twice counts once, using the larger estimate.
            var counted: [(a: Activity, kcal: Double)] = []
            for a in actsByDay[day] ?? [] {
                if d.lifting > 0, a.type.hasPrefix("Strength") || a.type == "WeightTraining" || a.type == "Core" { continue }
                let kcal = a.calories ?? Energy.activity(type: a.type == "Volleyball" ? a.title : a.type, seconds: a.seconds, meters: a.meters, effort: a.effort, pounds: pounds)
                if let j = counted.firstIndex(where: { $0.a.overlaps(a.start, a.start.addingTimeInterval(a.seconds)) }) {
                    if kcal > counted[j].kcal { counted[j] = (a, kcal) }
                } else { counted.append((a, kcal)) }
            }
            d.activity = counted.reduce(0) { $0 + $1.kcal }
            // Steps taken during a run or match are already in its calories.
            let steps = (stepsByDay[day] ?? []).reduce(0.0) { sum, bucket in
                let end = bucket.key.addingTimeInterval(HealthService.bucket)
                let busy = counted.reduce(0.0) { $0 + max(0, min(end, $1.a.start.addingTimeInterval($1.a.seconds)).timeIntervalSince(max(bucket.key, $1.a.start))) }
                return sum + Double(bucket.value) * max(0, 1 - busy / HealthService.bucket)
            }
            d.steps = Energy.steps(steps, pounds: pounds)
            days.append(d)
        }
        // Always the same six weeks, whatever period is on screen.
        guard count >= Self.maintenanceDays else {
            let full = EnergyBook(days: Self.maintenanceDays, context: context, health: health, includeStrava: includeStrava)
            (maintenance, maintenanceTomorrow, burnEstimate) = (full.maintenance, full.maintenanceTomorrow, full.burnEstimate)
            return
        }
        let from = cal.date(byAdding: .day, value: 1 - Self.maintenanceDays, to: today)!
        let recent = weights.filter { $0.date >= from }.map { ($0.date, $0.pounds) }, food = days.filter { $0.date >= from && $0.isComplete }
        maintenance = Energy.maintenance(weights: recent, eaten: food.filter { $0.date < today }.map { ($0.date, $0.eaten.calories) })
        maintenanceTomorrow = Energy.maintenance(weights: recent, eaten: food.map { ($0.date, $0.eaten.calories) })
        let past = food.filter { $0.date < today }
        burnEstimate = past.isEmpty ? nil : past.reduce(0) { $0 + $1.burned } / Double(past.count)
    }
}
