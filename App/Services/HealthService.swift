import Foundation
import HealthKit
import SwiftData

@MainActor @Observable
final class HealthService {
    private let store = HKHealthStore()
    /// Steps per 15 minutes, so steps during a run can be told apart from the rest of the day.
    private(set) var stepBuckets: [Date: Int] = [:]
    private(set) var stepsByDay: [Date: Int] = [:]
    nonisolated static let bucket: TimeInterval = 900
    var stepsToday: Int? { stepsByDay[Calendar.current.startOfDay(for: .now)] }

    func refresh(into context: ModelContext, skipStrava: Bool) async throws {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        try await store.requestAuthorization(toShare: [], read: [
            HKQuantityType(.stepCount), HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.distanceWalkingRunning), HKQuantityType(.bodyMass), .workoutType(),
        ])
        // A year the first time, then only what can still change.
        stepBuckets.merge(try await Self.steps(days: stepBuckets.isEmpty ? 365 : 3, store)) { $1 }
        stepsByDay = Dictionary(grouping: stepBuckets) { Calendar.current.startOfDay(for: $0.key) }.mapValues { $0.reduce(0) { $0 + $1.value } }
        try await importWeights(into: context)
        try await importWorkouts(into: context, skipStrava: skipStrava)
    }

    nonisolated private static func steps(days: Int, _ store: HKHealthStore) async throws -> [Date: Int] {
        let today = Calendar.current.startOfDay(for: .now)
        let start = Calendar.current.date(byAdding: .day, value: 1 - days, to: today)!
        // Statistics merge the iPhone and Watch, so steps are not counted twice.
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(.stepCount), predicate: HKQuery.predicateForSamples(withStart: start, end: nil)),
            options: .cumulativeSum, anchorDate: today, intervalComponents: DateComponents(minute: 15))
        var out: [Date: Int] = [:]
        for s in try await query.result(for: store).statistics() {
            if let n = s.sumQuantity()?.doubleValue(for: .count()), n > 0 { out[s.startDate] = Int(n.rounded()) }
        }
        return out
    }

    private func importWeights(into context: ModelContext) async throws {
        let since = Date.now.addingTimeInterval(-365 * 86_400)
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.bodyMass), predicate: HKQuery.predicateForSamples(withStart: since, end: nil))],
            sortDescriptors: [SortDescriptor(\.startDate)])
        let known = Set(((try? context.fetch(FetchDescriptor<WeightEntry>())) ?? []).compactMap(\.externalID))
        for s in try await query.result(for: store) where !known.contains(s.uuid.uuidString) {
            context.insert(WeightEntry(date: s.startDate, pounds: s.quantity.doubleValue(for: .pound()), externalID: s.uuid.uuidString))
        }
    }

    private func importWorkouts(into context: ModelContext, skipStrava: Bool) async throws {
        let since = Date.now.addingTimeInterval(-90 * 86_400)
        let query = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForSamples(withStart: since, end: nil))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)])
        let workouts = try await query.result(for: store)
        let existing = (try? context.fetch(FetchDescriptor<Activity>())) ?? []
        let known = Set(existing.compactMap(\.externalID))
        for w in workouts where !known.contains(w.uuid.uuidString) {
            let bundle = w.sourceRevision.source.bundleIdentifier.lowercased()
            if skipStrava && bundle.contains("strava") { continue }
            // The same session recorded in Strava and on the Watch should appear once.
            if existing.contains(where: { $0.source != .health && $0.overlaps(w.startDate, w.endDate) }) { continue }
            let name = Self.name(w.workoutActivityType)
            let a = Activity(type: name, title: name, start: w.startDate, seconds: w.duration, source: .health, externalID: w.uuid.uuidString)
            a.meters = w.statistics(for: HKQuantityType(.distanceWalkingRunning))?.sumQuantity()?.doubleValue(for: .meter())
            a.calories = w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
            a.heartRate = w.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?.doubleValue(for: .count().unitDivided(by: .minute()))
            context.insert(a)
        }
        try context.save()
    }

    private static func name(_ t: HKWorkoutActivityType) -> String {
        switch t {
        case .running: "Run"
        case .walking: "Walk"
        case .cycling: "Ride"
        case .volleyball: "Volleyball"
        case .hiking: "Hike"
        case .swimming: "Swim"
        case .yoga: "Yoga"
        case .rowing: "Row"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "Strength (Watch)"
        case .coreTraining: "Core"
        case .highIntensityIntervalTraining: "HIIT"
        default: "Workout"
        }
    }
}
