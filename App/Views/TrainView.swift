import FitnessCore
import SwiftData
import SwiftUI

struct TrainView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Plan> { $0.isActive }) private var active: [Plan]
    @Query(filter: #Predicate<Workout> { $0.finishedAt != nil }, sort: \Workout.startedAt, order: .reverse) private var done: [Workout]
    @Query(filter: #Predicate<Workout> { $0.finishedAt == nil }) private var unfinished: [Workout]
    @Query(sort: \Activity.start, order: .reverse) private var activities: [Activity]
    @State private var open: Workout?
    @State private var showPlans = false
    @State private var showActivity = false

    var body: some View {
        NavigationStack {
            List {
                if let w = unfinished.first {
                    Section { Button { open = w } label: { Label("Resume \(w.name)", systemImage: "play.fill") }; CancelWorkoutButton(workout: w) }
                }
                Section(active.first?.name ?? "Plan") {
                    ForEach(active.first?.orderedDays ?? []) { day in
                        NavigationLink { PlanDayView(day: day) { start(day) } } label: {
                            VStack(alignment: .leading) {
                                Text(day.name)
                                Text(([day.weekday.map { Calendar.current.weekdaySymbols[$0 - 1] }, "\(day.items.count) exercises"] as [String?]).compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button(active.isEmpty ? "Choose a plan" : "Change or import plan") { showPlans = true }
                }
                Section {
                    // One workout at a time: with one under way, the Resume button above is the way in.
                    if unfinished.isEmpty { Button("Start an empty workout", systemImage: "plus") { open = WorkoutBuilder.blank(in: context) } }
                    Button("Log volleyball or other activity", systemImage: "figure.volleyball") { showActivity = true }
                }
                if !activities.isEmpty {
                    Section("Runs, volleyball and other") {
                        ForEach(activities.prefix(3)) { ActivityRow(activity: $0) }
                        if activities.count > 3 { NavigationLink("All activities") { List(activities) { ActivityRow(activity: $0) }.navigationTitle("Activities") } }
                    }
                }
                Section("Workout history") {
                    if done.isEmpty { Text("Finished workouts appear here.").foregroundStyle(.secondary) }
                    ForEach(done.prefix(100)) { w in
                        NavigationLink { WorkoutDetail(workout: w) } label: {
                            LabeledContent { Text(w.startedAt, format: .dateTime.month().day().year()) } label: {
                                Text(w.name)
                                Text("\(w.exercises.count) \(w.exercises.count == 1 ? "exercise" : "exercises") · \(Int(w.volume).formatted()) lb")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Train")
            .sheet(isPresented: $showPlans) { PlansView() }
            .sheet(isPresented: $showActivity) { ActivityForm() }
            .fullScreenCover(item: $open) { WorkoutView(workout: $0) }
        }
    }
    /// The button that calls this says Resume when a workout is under way.
    private func start(_ day: PlanDay) { open = unfinished.first ?? WorkoutBuilder.start(day, in: context) }
}

struct PlanDayView: View {
    var day: PlanDay
    var start: () -> Void
    @Query(filter: #Predicate<Workout> { $0.finishedAt == nil }) private var unfinished: [Workout]
    var body: some View {
        // The coach can remove a day while this screen is open.
        if day.modelContext == nil || day.isDeleted { ContentUnavailableView("This day was removed from your plan", systemImage: "calendar") } else { content }
    }
    private var content: some View {
        List {
            ForEach(day.orderedItems) { item in
                NavigationLink { ExerciseHistoryView(name: item.name) } label: { HStack { GuideButton(name: item.name); LabeledContent(item.name, value: item.targetText) } }
            }
        }
        .navigationTitle(day.name)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if let w = unfinished.first { Text("\(w.name) is in progress. Finish or cancel it to start another.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                Button(action: start) { Text(unfinished.first.map { "Resume \($0.name)" } ?? "Start workout").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding().background(.bar)
        }
    }
}

struct WorkoutDetail: View {
    @Bindable var workout: Workout
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    var body: some View {
        List {
            ForEach(workout.ordered) { e in
                Section(e.name) {
                    ForEach(Array(e.completed.enumerated()), id: \.offset) { i, s in LabeledContent("Set \(i + 1)", value: s.label(e.kind)) }
                    if !e.note.isEmpty { Text(e.note).foregroundStyle(.secondary) }
                }
            }
            Section("Notes") { TextField("Add a note", text: $workout.notes, axis: .vertical) }
            Button("Delete workout", role: .destructive) { confirmDelete = true }
        }
        .navigationTitle(workout.name)
        .confirmationDialog("Delete this workout?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { dismiss(); context.deleteAfterDismissal(workout) }
        }
    }
}

struct PlansView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Plan.createdAt, order: .reverse) private var plans: [Plan]
    @State private var address = ""
    @State private var isLoading = false
    @State private var draft: PlanDraft?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("https://", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button { Task { await load() } } label: {
                        HStack { Text("Import from website"); if isLoading { Spacer(); ProgressView() } }
                    }
                    .disabled(address.isEmpty || isLoading)
                } footer: {
                    Text("JEFIT routine and program pages are read directly. For other sites, the page text is sent to Claude to pull out the plan.")
                }
                if !plans.isEmpty {
                    Section("Your plans") {
                        ForEach(plans) { p in
                            Button {
                                for q in plans { q.isActive = q === p }
                                dismiss()
                            } label: { HStack { Text(p.name).foregroundStyle(.primary); Spacer(); if p.isActive { Image(systemName: "checkmark") } } }
                        }
                        .onDelete { for i in $0 { context.delete(plans[i]) } }
                    }
                }
                if let p = PlanImporter.personal { Section("Made for you") { row(p) } }
                Section("Presets from JEFIT") { ForEach(PlanImporter.presets, id: \.source) { row($0) } }
            }
            .navigationTitle("Plans").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .errorAlert($error)
            .sheet(isPresented: .init(get: { draft != nil }, set: { if !$0 { draft = nil } })) {
                if let draft { PlanPreview(plan: draft) { Plan.add(draft, to: context); self.draft = nil; dismiss() } }
            }
        }
    }
    private func row(_ p: PlanDraft) -> some View {
        Button { draft = p } label: {
            VStack(alignment: .leading) {
                Text(p.name).foregroundStyle(.primary)
                Text("\(p.days.count) workouts").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do { draft = try await PlanImporter.load(address) } catch { self.error = error.localizedDescription }
    }
}

struct PlanPreview: View {
    var plan: PlanDraft
    var use: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(plan.days.enumerated()), id: \.offset) { _, d in
                    Section(d.name) {
                        ForEach(Array(d.items.enumerated()), id: \.offset) { _, item in
                            HStack { GuideButton(name: item.name); LabeledContent(item.name, value: item.targetText) }
                        }
                    }
                }
                if plan.source.hasPrefix("http"), let url = URL(string: plan.source) { Link("View source", destination: url) }
            }
            .navigationTitle(plan.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Use plan", action: use) }
            }
        }
    }
}

struct ActivityForm: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var type = "Volleyball"
    @State private var format = "Pickup"
    @State private var start = Date.now.addingTimeInterval(-5400)
    @State private var minutes = 90
    @State private var effort = 6
    @State private var notes = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("Activity", selection: $type) { ForEach(["Volleyball", "Run", "Ride", "Swim", "Yoga", "Other"], id: \.self) { Text($0) } }
                if type == "Volleyball" { Picker("Type", selection: $format) { ForEach(["Pickup", "Match", "Practice", "Beach"], id: \.self) { Text($0) } } }
                DatePicker("Started", selection: $start, in: ...Date.now)
                Stepper("\(minutes) minutes", value: $minutes, in: 5...600, step: 5)
                Stepper("Effort \(effort) of 10", value: $effort, in: 1...10)
                TextField("Notes, such as sets won or a sore shoulder", text: $notes, axis: .vertical)
            }
            .navigationTitle("Log activity").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let a = Activity(type: type, title: type == "Volleyball" ? "Volleyball: \(format)" : type, start: start, seconds: Double(minutes * 60), source: .manual)
                        a.effort = effort; a.notes = notes
                        context.insert(a)
                        dismiss()
                    }
                }
            }
        }
    }
}
