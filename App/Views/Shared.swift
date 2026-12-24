import FitnessCore
import SwiftData
import SwiftUI

extension Color {
    static let protein = Color.red, carbs = Color.blue, fat = Color.orange
}

struct MacroBars: View {
    var eaten: Macros
    var goal: Macros
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(Int(eaten.calories), format: .number).font(.largeTitle.bold()).contentTransition(.numericText())
                Text("of \(Int(goal.calories)) kcal").foregroundStyle(.secondary)
                Spacer()
                let left = Int(goal.calories - eaten.calories)
                Text(left >= 0 ? "\(left) left" : "\(-left) over").font(.subheadline.weight(.medium)).foregroundStyle(left >= 0 ? Color.secondary : .orange)
            }
            ProgressView(value: fraction(eaten.calories, goal.calories)).tint(.green)
            HStack(spacing: 16) {
                bar("Protein", eaten.protein, goal.protein, .protein)
                bar("Carbs", eaten.carbs, goal.carbs, .carbs)
                bar("Fat", eaten.fat, goal.fat, .fat)
            }
        }
        .padding(.vertical, 6)
    }
    private func bar(_ name: String, _ value: Double, _ goal: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text("\(Int(value)) / \(Int(goal)) g").font(.caption.weight(.semibold)).monospacedDigit()
            ProgressView(value: fraction(value, goal)).tint(color)
        }
        .accessibilityElement(children: .combine)
    }
    private func fraction(_ a: Double, _ b: Double) -> Double { b > 0 ? min(max(a / b, 0), 1) : 0 }
}

struct MacroLine: View {
    var macros: Macros
    var body: some View {
        Text("\(Int(macros.calories)) kcal · P \(Int(macros.protein)) · C \(Int(macros.carbs)) · F \(Int(macros.fat))")
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }
}

struct ActivityRow: View {
    var activity: Activity
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).frame(width: 26).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.title)
                Text(activity.detail).font(.caption).foregroundStyle(.secondary)
                if activity.source == .strava { Text("From Strava").font(.caption2).foregroundStyle(.orange) }
            }
            Spacer()
            Text(activity.start, format: .dateTime.month().day()).font(.caption).foregroundStyle(.secondary)
        }
    }
    private var icon: String {
        let t = activity.type.lowercased()
        if t.contains("run") { return "figure.run" }
        if t.contains("volleyball") { return "figure.volleyball" }
        if t.contains("ride") { return "figure.outdoor.cycle" }
        if t.contains("walk") || t.contains("hike") { return "figure.walk" }
        if t.contains("swim") { return "figure.pool.swim" }
        return "figure.mixed.cardio"
    }
}

extension View {
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert("Something went wrong", isPresented: .init(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message.wrappedValue ?? "") }
    }
}

extension ModelContext {
    /// Waits for the closing animation, because a view that is still on screen must not read a deleted model.
    @MainActor func deleteAfterDismissal(_ model: some PersistentModel) {
        Task { try? await Task.sleep(for: .seconds(0.7)); delete(model); try? save() }
    }
}
