import FitnessCore
import SwiftData
import SwiftUI
import UserNotifications

extension SetRecord {
    func label(_ kind: ExerciseKind) -> String {
        switch kind {
        case .timed: weight > 0 ? "\(seconds)s @ \(ProgressionAdvisor.format(weight)) lb" : "\(seconds)s"
        case .bodyweight where weight == 0: "\(reps) reps"
        default: "\(ProgressionAdvisor.format(weight)) lb × \(reps)"
        }
    }
}

@MainActor enum WorkoutBuilder {
    static func blank(in context: ModelContext) -> Workout {
        let w = Workout(name: "Workout")
        context.insert(w)
        return w
    }
    static func start(_ day: PlanDay, in context: ModelContext) -> Workout {
        let w = Workout(name: day.name)
        context.insert(w)
        for item in day.orderedItems { add(item.name, item.kind, reps: item.reps, low: item.repsLow, seconds: item.seconds, rest: item.rest, to: w, in: context) }
        try? context.save()
        return w
    }
    static func add(_ name: String, _ kind: ExerciseKind, reps: [Int] = [], low: Int? = nil, seconds: Int = 0, rest: Int = 90, to w: Workout, in context: ModelContext) {
        let e = ExerciseEntry(name: name, kind: kind, order: (w.exercises.map(\.order).max() ?? -1) + 1, date: w.startedAt, targetReps: reps, targetLow: low, targetSeconds: seconds, rest: rest)
        e.workout = w
        context.insert(e)
        for (i, r) in plannedSets(.init(name: name, kind: kind, reps: reps, repsLow: low, seconds: seconds, rest: rest), in: context).enumerated() {
            let s = SetEntry(order: i, record: r)
            s.entry = e
            context.insert(s)
        }
    }
    /// Today's weights and reps, going by history. Keeps the planned number of sets even if last time was shorter or longer.
    static func plannedSets(_ item: PlanDraft.Item, in context: ModelContext) -> [SetRecord] {
        let planned = ProgressionAdvisor.advise(name: item.name, kind: item.kind, history: History.sessions(item.name, in: context, limit: 5),
                                                target: item.reps, low: item.repsLow, targetSeconds: item.seconds).sets
        guard !item.reps.isEmpty, let last = planned.last else { return planned }
        return item.reps.indices.map { i in
            if i < planned.count { return planned[i] }
            var r = last
            if item.kind != .timed { r.reps = item.reps[i] }
            return r
        }
    }
    static func advice(for e: ExerciseEntry, in context: ModelContext) -> Advice {
        ProgressionAdvisor.advise(name: e.name, kind: e.kind, history: History.sessions(e.name, in: context, limit: 5), target: e.targetReps, low: e.targetLow, targetSeconds: e.targetSeconds)
    }
}

struct WorkoutView: View {
    @Bindable var workout: Workout
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var restEnd: Date?
    @State private var adding = false
    @State private var adjusting: AdjustRequest?
    @State private var swapping: ExerciseEntry?
    @State private var undo: (before: WorkoutDraft, after: WorkoutDraft)?
    @State private var confirmFinish = false
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            List {
                Section { CancelWorkoutButton(workout: workout) { stopRest(); dismiss() } }
                Section {
                    Button("Adjust this workout", systemImage: "wand.and.stars") { editing = false; adjusting = AdjustRequest(exercise: nil) }
                    if let undo, workout.draft == undo.after {
                        Button("Undo last change", systemImage: "arrow.uturn.backward") { workout.apply(undo.before, in: context); self.undo = nil }
                    }
                } footer: { Text("Machine busy, something hurts, short on time? This changes today only, not your plan.") }
                ForEach(workout.ordered) { e in
                    ExerciseSection(entry: e, editing: $editing, setDone: { rest(e.rest) }, adjust: { adjusting = AdjustRequest(exercise: e.name) },
                                    swap: { swapping = e }, later: { moveToEnd(e) })
                }
                Button("Add exercise", systemImage: "plus") { adding = true }
                Section("Workout notes") { TextField("How did it go?", text: $workout.notes, axis: .vertical).focused($editing) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(workout.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Minimize", systemImage: "chevron.down") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Finish") { editing = false; confirmFinish = true }.disabled(!workout.exercises.contains { $0.sets.contains(where: \.done) })
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = false } }
            }
            .safeAreaInset(edge: .bottom) { if let restEnd { RestBar(end: restEnd, add: { rest(Int(restEnd.timeIntervalSinceNow) + 15) }, stop: stopRest) } }
            .sheet(isPresented: $adding) { ExercisePicker { name, kind in WorkoutBuilder.add(name, kind, to: workout, in: context) } }
            .sheet(item: $adjusting) { r in AdjustWorkoutView(workout: workout, exercise: r.exercise) { change($0) } }
            .sheet(item: $swapping) { e in ExercisePicker(title: "Swap \(e.name)") { name, kind in swap(e, name, kind) } }
            .confirmationDialog("Finish this workout?", isPresented: $confirmFinish, titleVisibility: .visible) {
                Button("Finish workout", action: finish)
                Button("Keep going", role: .cancel) {}
            } message: {
                let left = workout.setsLeft
                Text(left == 0 ? "Every set is done." : "\(left) \(left == 1 ? "set isn't" : "sets aren't") done and won't be saved.")
            }
        }
    }

    private func change(_ after: WorkoutDraft) {
        let before = workout.draft
        workout.apply(after, in: context)
        undo = (before, workout.draft)
    }
    private func moveToEnd(_ e: ExerciseEntry) {
        var d = workout.draft
        guard let i = workout.ordered.firstIndex(where: { $0 === e }) else { return }
        d.entries.append(d.entries.remove(at: i))
        change(d)
    }
    /// Finished sets stay with the old exercise; the rest move to the new one.
    private func swap(_ e: ExerciseEntry, _ name: String, _ kind: ExerciseKind) {
        var d = workout.draft
        guard name != e.name, !d.entries.contains(where: { $0.item.name == name }), let i = workout.ordered.firstIndex(where: { $0 === e }) else { return }
        var old = d.entries[i]
        let timed = kind == .timed, count = max(1, old.left.count), top = old.item.kind == .timed ? 12 : old.item.reps.last ?? 10
        let item = PlanDraft.Item(name: name, kind: kind, reps: Array(repeating: timed ? 1 : top, count: count), repsLow: timed ? nil : old.item.repsLow,
                                  seconds: timed ? max(old.item.seconds, 30) : 0, rest: old.item.rest)
        let new = WorkoutDraft.Entry(item: item, rows: WorkoutBuilder.plannedSets(item, in: context).map { .init(record: $0, done: false) })
        old.rows = old.done
        if old.rows.isEmpty {
            if !old.note.isEmpty { d.notes += (d.notes.isEmpty ? "" : "\n") + "\(old.item.name): \(old.note)" }
            d.entries[i] = new
        } else { d.entries[i] = old; d.entries.insert(new, at: i + 1) }
        change(d)
    }

    private func finish() {
        stopRest()
        for e in workout.exercises {
            for s in e.sets where !s.done { context.delete(s) }
            if !e.sets.contains(where: \.done) { context.delete(e) }
        }
        workout.finishedAt = .now
        try? context.save()
        dismiss()
    }

    private func rest(_ seconds: Int) {
        stopRest()
        guard seconds > 0 else { return }
        restEnd = .now.addingTimeInterval(Double(seconds))
        Task {
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true, let left = restEnd?.timeIntervalSinceNow, left > 1 else { return }
            let content = UNMutableNotificationContent()
            content.title = "Rest is over"; content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "rest", content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: left, repeats: false)))
        }
    }
    private func stopRest() {
        restEnd = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["rest"])
    }
}

/// Deletes a workout under way. Asks first only if something would be lost.
struct CancelWorkoutButton: View {
    var workout: Workout
    var onCancel: () -> Void = {}
    @Environment(\.modelContext) private var context
    @State private var confirm = false
    var body: some View {
        Button("Cancel workout", systemImage: "xmark.circle", role: .destructive) { if workout.hasProgress { confirm = true } else { cancel() } }
            .foregroundStyle(.red)
            .confirmationDialog("Cancel this workout?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Delete workout", role: .destructive, action: cancel)
                Button("Keep workout", role: .cancel) {}
            } message: { Text("The sets and notes you've logged in it will be deleted.") }
    }
    private func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["rest"])
        onCancel()
        context.deleteAfterDismissal(workout)
    }
}

private struct RestBar: View {
    var end: Date
    var add: () -> Void
    var stop: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { t in
            HStack {
                if t.date < end { Text("Rest"); Text(timerInterval: Date.now...max(end, .now), countsDown: true).monospacedDigit().bold() } else { Text("Go").bold() }
                Spacer()
                if t.date < end { Button("+15s", action: add).buttonStyle(.bordered) }
                Button(t.date < end ? "Skip" : "Close", action: stop).buttonStyle(.bordered)
            }
            .padding().background(.bar)
            .sensoryFeedback(.success, trigger: t.date >= end)
        }
    }
}

private struct ExerciseSection: View {
    @Bindable var entry: ExerciseEntry
    var editing: FocusState<Bool>.Binding
    var setDone: () -> Void
    var adjust: () -> Void
    var swap: () -> Void
    var later: () -> Void
    @Environment(\.modelContext) private var context
    /// The last three times this exercise was done, newest first.
    @State private var recent: [ExerciseEntry] = []
    @State private var advice: Advice?

    var body: some View {
        Section {
            ForEach(recent) { past in
                VStack(alignment: .leading, spacing: 3) {
                    Text(past.date, format: .dateTime.month().day().year()).font(.caption.weight(.semibold))
                    Text(past.completed.map { $0.label(past.kind) }.joined(separator: ", ")).font(.footnote).monospacedDigit()
                    if !past.note.isEmpty { Label(past.note, systemImage: "note.text").font(.footnote).foregroundStyle(.primary) }
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            if let advice {
                VStack(alignment: .leading, spacing: 2) {
                    Label(advice.headline, systemImage: advice.action == .increase ? "arrow.up.circle.fill" : advice.action == .deload || advice.action == .easeBack ? "arrow.down.circle.fill" : "target")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(advice.action == .increase ? Color.green : .accentColor)
                    Text(advice.reason).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(entry.ordered) { s in SetRow(set: s, kind: entry.kind, editing: editing, onDone: setDone) }
                .onDelete { offsets in
                    let rows = entry.ordered
                    for i in offsets { context.delete(rows[i]) }
                }
            Button("Add set", systemImage: "plus") {
                let s = SetEntry(order: (entry.sets.map(\.order).max() ?? -1) + 1, record: entry.ordered.last?.record ?? SetRecord(reps: 10, seconds: 30))
                s.entry = entry
                context.insert(s)
            }
            .font(.subheadline)
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "note.text").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Notes on this exercise, for next time", text: $entry.note, axis: .vertical).focused(editing)
            }
            .font(.subheadline)
        } header: {
            HStack {
                NavigationLink { ExerciseHistoryView(name: entry.name) } label: { Text(entry.name).font(.headline).textCase(nil) }
                GuideButton(name: entry.name).font(.body)
                Spacer()
                Menu {
                    Picker("Track by", selection: $entry.kind) {
                        Text("Weight and reps").tag(ExerciseKind.weighted)
                        Text("Reps").tag(ExerciseKind.bodyweight)
                        Text("Time").tag(ExerciseKind.timed)
                    }
                    Picker("Rest", selection: $entry.rest) { ForEach([0, 30, 45, 60, 75, 90, 120, 150, 180, 210, 240, 300], id: \.self) { Text($0 == 0 ? "No timer" : "\($0)s").tag($0) } }
                    Button("Busy or hurts: adjust", systemImage: "wand.and.stars", action: adjust)
                    Button("Swap exercise", systemImage: "arrow.left.arrow.right", action: swap)
                    Button("Do later", systemImage: "arrow.down.to.line", action: later)
                    Button("Remove exercise", systemImage: "trash", role: .destructive) { context.delete(entry) }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .task(id: "\(entry.name)|\(entry.kind.rawValue)|\(entry.targetReps)|\(entry.targetLow ?? 0)") {
            recent = History.entries(entry.name, in: context, limit: 3)
            advice = WorkoutBuilder.advice(for: entry, in: context)
        }
    }
}

private struct SetRow: View {
    @Bindable var set: SetEntry
    var kind: ExerciseKind
    var editing: FocusState<Bool>.Binding
    var onDone: () -> Void
    @State private var holdStart: Date?

    var body: some View {
        HStack {
            Text("\(set.order + 1)").foregroundStyle(.secondary).frame(width: 22)
            if kind != .bodyweight || set.weight > 0 {
                field(TextField("0", value: $set.weight, format: .number).keyboardType(.decimalPad), "lb")
            }
            if kind == .timed {
                field(TextField("0", value: $set.seconds, format: .number).keyboardType(.numberPad), "sec")
                Button(holdStart == nil ? "Start timer" : "Stop timer", systemImage: holdStart == nil ? "stopwatch" : "stop.circle.fill") {
                    if let s = holdStart { set.seconds = max(1, Int(Date.now.timeIntervalSince(s))); holdStart = nil; complete(true) } else { holdStart = .now }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                if let holdStart { Text(holdStart, style: .timer).monospacedDigit().frame(width: 48) }
            } else {
                field(TextField("0", value: $set.reps, format: .number).keyboardType(.numberPad), "reps")
            }
            Spacer(minLength: 0)
            Button(set.done ? "Mark set not done" : "Mark set done", systemImage: set.done ? "checkmark.circle.fill" : "circle") { complete(!set.done) }
                .labelStyle(.iconOnly).font(.title2).foregroundStyle(set.done ? Color.green : .secondary).buttonStyle(.borderless)
        }
        .sensoryFeedback(.impact, trigger: set.done)
    }
    private func complete(_ done: Bool) {
        editing.wrappedValue = false
        set.done = done
        guard done else { return }
        // Carry a new weight down to later sets that don't have one yet.
        if set.weight > 0 { for s in set.entry?.sets ?? [] where s.order > set.order && !s.done && s.weight == 0 { s.weight = set.weight } }
        onDone()
    }
    private func field(_ f: some View, _ unit: String) -> some View {
        HStack(spacing: 4) {
            f.multilineTextAlignment(.trailing).focused(editing).frame(width: 56).padding(.vertical, 6).padding(.horizontal, 4)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8)).monospacedDigit()
            Text(unit).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ExercisePicker: View {
    var title = "Add exercise"
    var pick: (String, ExerciseKind) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var yours: [String] = []
    @State private var others: [CatalogExercise] = []

    var body: some View {
        NavigationStack {
            List {
                let term = search.trimmingCharacters(in: .whitespaces)
                let mine = yours.filter { matches($0, term) }
                let rest = others.filter { matches($0.name + " " + $0.muscle, term) }
                if !term.isEmpty, !(yours + others.map(\.name)).contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
                    Button("Add “\(term)”", systemImage: "plus") { choose(term, nil) }
                }
                if !mine.isEmpty { Section("Done before") { ForEach(mine, id: \.self) { n in HStack { Button(n) { choose(n, nil) }.foregroundStyle(.primary); Spacer(); GuideButton(name: n) } } } }
                if !rest.isEmpty {
                    Section("All exercises") {
                        ForEach(rest, id: \.name) { e in
                            HStack {
                                Button { choose(e.name, e.kind) } label: {
                                    VStack(alignment: .leading) { Text(e.name).foregroundStyle(.primary); Text(e.muscle).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                GuideButton(name: e.name)
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or muscle")
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .task {
                let logged = (try? context.fetch(FetchDescriptor<ExerciseEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? []
                var seen = Set<String>()
                yours = logged.map(\.name).filter { seen.insert($0).inserted }
                others = Catalog.adding(PlanImporter.catalog, to: yours).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
    }
    /// Every typed word has to appear, in any order.
    private func matches(_ text: String, _ term: String) -> Bool {
        term.split(separator: " ").allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }
    private func choose(_ name: String, _ kind: ExerciseKind?) {
        pick(name, History.entries(name, in: context, limit: 1).first?.kind ?? kind ?? .guess(name))
        dismiss()
    }
}
