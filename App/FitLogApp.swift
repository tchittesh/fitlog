import SwiftData
import SwiftUI

@main
struct FitLogApp: App {
    @State private var health = HealthService()
    @State private var strava = StravaService()
    @State private var coach = Coach()

    init() { Pref.registerDefaults() }

    var body: some Scene {
        WindowGroup { RootView().environment(health).environment(strava).environment(coach) }
            .modelContainer(for: [Plan.self, Workout.self, Activity.self, FoodEntry.self, WeightEntry.self])
    }
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Environment(HealthService.self) private var health
    @Environment(StravaService.self) private var strava

    var body: some View {
        TabView {
            TodayView().tabItem { Label("Today", systemImage: "sun.max") }
            TrainView().tabItem { Label("Train", systemImage: "dumbbell") }
            FoodView().tabItem { Label("Food", systemImage: "fork.knife") }
            ProgressTab().tabItem { Label("Progress", systemImage: "chart.line.uptrend.xyaxis") }
            CoachView().tabItem { Label("Coach", systemImage: "bubble.left.and.text.bubble.right") }
        }
        // Tapping a number selects it, so typing replaces the old value instead of adding digits to it.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard let field = note.object as? UITextField, [.numberPad, .decimalPad].contains(field.keyboardType) else { return }
            DispatchQueue.main.async { field.selectAll(nil) }
        }
        .onChange(of: phase) { if phase == .background { MaintenanceNotice.schedule(context, health) } }
        .task(id: phase) {
            guard phase == .active else { return }
            // Strava first, so Health can skip sessions that are already here. Problems show up on manual sync in Settings.
            if strava.isConnected { _ = try? await strava.sync(into: context) }
            try? await health.refresh(into: context, skipStrava: strava.isConnected)
        }
    }
}
