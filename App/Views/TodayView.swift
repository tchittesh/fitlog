import FitnessCore
import SwiftData
import SwiftUI

struct TodayView: View {
    @Environment(HealthService.self) private var health
    @Query(filter: #Predicate<Plan> { $0.isActive }) private var plans: [Plan]
    @Query(sort: \Workout.startedAt, order: .reverse) private var workouts: [Workout]
    @Query private var foods: [FoodEntry]
    @Query private var activities: [Activity]
    @Query(sort: \WeightEntry.date) private var weighIns: [WeightEntry]
    @AppStorage(Pref.calories) private var calories = 2000.0
    @AppStorage(Pref.protein) private var protein = 120.0
    @AppStorage(Pref.carbs) private var carbs = 230.0
    @AppStorage(Pref.fat) private var fat = 65.0
    @State private var open: Workout?
    @State private var energy = EnergyBook()
    @State private var showMaintenance = false
    @AppStorage(Pref.maintenanceSeen) private var maintenanceSeen = 0.0
    @State private var showSettings = false
    @Environment(\.modelContext) private var context

    init() {
        let today = Calendar.current.startOfDay(for: .now)
        _foods = Query(filter: #Predicate { $0.date >= today })
        // The whole week, because the energy totals need it. Only today's are listed.
        let week = Calendar.current.date(byAdding: .day, value: -7, to: today)!
        _activities = Query(filter: #Predicate { $0.start >= week }, sort: \.start, order: .reverse)
    }

    var body: some View {
        NavigationStack {
            List {
                // Shown when the number first appears, and again if it moves a lot.
                if let kcal = energy.maintenance.kcal, abs(kcal - maintenanceSeen) >= 100 {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(maintenanceSeen == 0 ? "Your maintenance calories are ready" : "Your maintenance calories have changed", systemImage: "sparkles").font(.headline)
                            Text("Going by your food and weight, you maintain at about \(MaintenanceView.round(kcal)) kcal a day.")
                            Button("Review my goals") { showMaintenance = true }.buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 4)
                    }
                }
                Section("Eaten today") {
                    MacroBars(eaten: foods.reduce(Macros()) { $0 + $1.macros },
                              goal: Macros(calories: calories, protein: protein, carbs: carbs, fat: fat))
                }
                Section("Workout") {
                    if let active = workouts.first(where: { $0.finishedAt == nil }) {
                        Button { open = active } label: { Label("Resume \(active.name)", systemImage: "play.fill") }
                        CancelWorkoutButton(workout: active)
                    } else if let day = nextDay {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(day.name).font(.headline)
                            Text(day.orderedItems.map(\.name).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Button { open = WorkoutBuilder.start(day, in: context) } label: { Label("Start workout", systemImage: "play.fill") }
                    } else {
                        Text(plans.isEmpty ? "Choose a plan in the Train tab." : "Rest day.").foregroundStyle(.secondary)
                    }
                }
                if let d = energy.today { EnergySection(today: d, week: energy.days.suffix(8).dropLast().filter(\.isComplete), noSteps: health.stepBuckets.isEmpty, book: energy) { showMaintenance = true } }
                Section("Steps") {
                    if let steps = health.stepsToday {
                        LabeledContent("Today") { Text(steps, format: .number).monospacedDigit() }
                    } else {
                        Text("No steps yet. Check that FitLog can read Steps in the Health app.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                let todays = activities.filter { Calendar.current.isDateInToday($0.start) }
                if !todays.isEmpty { Section("Today's activities") { ForEach(todays) { ActivityRow(activity: $0) } } }
            }
            .onAppear(perform: reload)
            .onChange(of: foods.reduce(0) { $0 + $1.calories }, reload)
            .onChange(of: health.stepsByDay, reload)
            .onChange(of: weighIns.map(\.pounds), reload)
            .onChange(of: workouts.first?.finishedAt, reload)
            .onChange(of: activities.map(\.start), reload)
            .navigationTitle("Today")
            .toolbar { Button("Settings", systemImage: "gearshape") { showSettings = true } }
            .sheet(isPresented: $showMaintenance) { MaintenanceView(progress: energy.maintenance, estimate: energy.burnEstimate) }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .fullScreenCover(item: $open) { WorkoutView(workout: $0) }
        }
    }

    private func reload() { energy = EnergyBook(days: EnergyBook.maintenanceDays, context: context, health: health) }

    /// Weekday plans follow the calendar; others go to the day after the last one done.
    private var nextDay: PlanDay? {
        guard let days = plans.first?.orderedDays, !days.isEmpty else { return nil }
        if days.contains(where: { $0.weekday != nil }) {
            let today = Calendar.current.component(.weekday, from: .now)
            return days.first { $0.weekday == today }
        }
        let names = days.map(\.name)
        guard let last = workouts.first(where: { $0.finishedAt != nil && names.contains($0.name) }),
              let i = names.firstIndex(of: last.name) else { return days[0] }
        return days[(i + 1) % days.count]
    }
}

private struct EnergySection: View {
    var today: DayEnergy
    var week: [DayEnergy]
    var noSteps: Bool
    var book: EnergyBook
    var openMaintenance: () -> Void
    var body: some View {
        Section {
            DisclosureGroup {
                row("Resting and daily living, all day", today.daily); row("Extra steps", today.steps); row("Runs, volleyball and other", today.activity); row("Lifting", today.lifting)
            } label: { LabeledContent("Burn today") { Text("about \(Int(today.burned)) kcal").monospacedDigit() } }
            LabeledContent("Eaten so far") { Text("\(Int(today.eaten.calories)) kcal").monospacedDigit() }
            LabeledContent(today.balance <= 0 ? "Room before a surplus" : "Surplus") { Text("\(Int(abs(today.balance))) kcal").monospacedDigit() }
            if !week.isEmpty {
                let total = week.reduce(0) { $0 + $1.balance }
                LabeledContent(total <= 0 ? "Deficit, past 7 days" : "Surplus, past 7 days") { Text("\(Int(abs(total))) kcal").monospacedDigit() }
            }
            MaintenanceRow(book: book, open: openMaintenance)
        } header: { Text("Energy balance") } footer: {
            Text("Estimates. \(noSteps ? "No step data yet, so the burn is probably low. " : "")" + (week.isEmpty ? "Log a full day of food to see your weekly total." : "The past 7 days count the \(week.count) with a full food log."))
        }
    }
    private func row(_ name: String, _ kcal: Double) -> some View { LabeledContent(name) { Text("\(Int(kcal))").monospacedDigit() }.font(.subheadline) }
}
