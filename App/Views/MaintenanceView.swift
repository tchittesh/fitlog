import FitnessCore
import SwiftData
import SwiftUI
import UserNotifications

/// Tells the user, once, that enough has been logged to measure their maintenance calories.
@MainActor enum MaintenanceNotice {
    static let id = "maintenance"

    static func enable() async -> Bool {
        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
        UserDefaults.standard.set(ok, forKey: Pref.maintenanceNotify)
        return ok
    }
    /// The number appears when a day's food log is finished, so on leaving the app, check whether tomorrow is the day.
    static func schedule(_ context: ModelContext, _ health: HealthService) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard UserDefaults.standard.bool(forKey: Pref.maintenanceNotify) else { return }
        let book = EnergyBook(days: EnergyBook.maintenanceDays, context: context, health: health)
        guard book.maintenance.kcal == nil, book.maintenanceTomorrow.kcal != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Your maintenance calories are ready"
        content.body = "FitLog has enough weigh-ins and food logs to measure them. Open it to check your goals."
        content.sound = .default
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: 9), repeats: false)))
    }
}

/// The measured number and a goal based on it, or what is still needed to get there.
struct MaintenanceView: View {
    var progress: MaintenanceProgress
    /// Average estimated burn over the same days, for comparison.
    var estimate: Double?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @AppStorage(Pref.maintenanceNotify) private var notify = false
    @AppStorage(Pref.maintenanceSeen) private var seen = 0.0
    @State private var pace = -300.0
    @State private var denied = false

    var body: some View {
        NavigationStack {
            List { if let kcal = progress.kcal { ready(kcal) } else { waiting } }
                .navigationTitle("Maintenance calories").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
                .onAppear { if let k = progress.kcal { seen = k } }
        }
    }

    @ViewBuilder private func ready(_ kcal: Double) -> some View {
        let resting = Energy.resting(pounds: EnergyBook.latestWeight(context), bodyFat: UserDefaults.standard.double(forKey: Pref.bodyFat))
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("About \(Self.round(kcal)) kcal a day").font(.title2.bold())
                Text("Eating this much should keep your weight steady.").foregroundStyle(.secondary)
            }
            if let estimate { LabeledContent("Estimate from steps and workouts", value: "\(Self.round(estimate)) kcal") }
        } footer: { Text("Measured from \(progress.weighIns) weigh-ins and \(progress.foodDays) days of food in the last 6 weeks. It updates as you log.") }
        if kcal < resting {
            Text("This is lower than your estimated resting burn, so some food probably wasn't logged. Keep logging before you change your goals.")
        } else {
            let goals = Energy.goals(maintenance: kcal, change: pace, current: Pref.goals)
            let problem = Result { try GoalCheck.check(goals, resting: resting) }.failure
            Section("Set your goals from this") {
                Picker("Aim", selection: $pace) {
                    Text("Lose about 0.6 lb a week").tag(-300.0)
                    Text("Lose about 1 lb a week").tag(-500.0)
                    Text("Stay the same").tag(0.0)
                    Text("Gain about 0.4 lb a week").tag(200.0)
                }
                DiffList(before: ProposalCard.rows(Pref.goals), after: ProposalCard.rows(goals))
                if let problem { Text(problem.localizedDescription).font(.footnote).foregroundStyle(.red) }
                Button("Use these goals") { Pref.goals = goals; dismiss() }.disabled(problem != nil || goals == Pref.goals)
            }
        }
    }

    @ViewBuilder private var waiting: some View {
        Section {
            step("Weigh-ins", progress.weighIns, MaintenanceProgress.weighInsNeeded)
            step("Days between first and last weigh-in", progress.span, MaintenanceProgress.spanNeeded)
            step("Full days of food in that time", progress.foodDays, progress.foodDaysNeeded)
        } header: { Text("Still to go") } footer: {
            Text("FitLog compares what you eat with how your weight changes over the last 6 weeks. That gives your real maintenance calories, which beats any estimate. A day counts once it's over and has at least 800 kcal logged.")
        }
        Section {
            if notify { Label("You'll get a notification when it's ready", systemImage: "bell.fill") } else {
                Button("Notify me when it's ready", systemImage: "bell") { Task { denied = !(await MaintenanceNotice.enable()) } }
            }
            if denied { Text("Notifications are off for FitLog. You can turn them on in the iPhone's Settings app.").font(.footnote).foregroundStyle(.secondary) }
        }
    }
    private func step(_ name: String, _ n: Int, _ needed: Int) -> some View {
        LabeledContent { Text("\(n) of \(needed)").monospacedDigit() } label: {
            Label(name, systemImage: n >= needed ? "checkmark.circle.fill" : "circle").foregroundStyle(n >= needed ? Color.green : .primary)
        }
    }
    static func round(_ v: Double) -> String { Int((v / 10).rounded() * 10).formatted() }
}

private extension Result { var failure: Failure? { if case .failure(let e) = self { e } else { nil } } }

struct MaintenanceRow: View {
    var book: EnergyBook
    var open: () -> Void
    var body: some View {
        let p = book.maintenance
        Button(action: open) {
            LabeledContent {
                if let k = p.kcal { Text("\(MaintenanceView.round(k)) kcal").monospacedDigit() } else { Text("Not ready yet") }
            } label: { Label(p.kcal == nil ? "Measured maintenance" : "Your maintenance", systemImage: "scalemass") }
        }
    }
}
