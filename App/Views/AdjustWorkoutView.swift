import FitnessCore
import SwiftData
import SwiftUI

struct AdjustRequest: Identifiable { let id = UUID(); var exercise: String? }

/// Reworks the rest of the workout under way. The plan is never touched.
struct AdjustWorkoutView: View {
    var workout: Workout
    var exercise: String?
    var apply: (WorkoutDraft) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var messages: [JSONValue] = []
    @State private var suggestion: (message: String, before: WorkoutDraft, after: WorkoutDraft?)?
    @State private var task: Task<Void, Never>?
    @State private var error: String?
    @FocusState private var typing: Bool

    private var ideas: [String] {
        if let exercise { return ["The equipment for \(exercise) is busy", "\(exercise) hurts my elbow", "\(exercise) hurts my shoulder", "\(exercise) hurts my knee"] }
        return ["My elbows hurt", "My knees hurt", "My shoulders hurt", "I only have 20 minutes left", "I'm more tired than usual"]
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField(suggestion == nil ? "What's going on?" : "Not quite right? Say what to change", text: $text, axis: .vertical).lineLimit(1...4).focused($typing)
                    if suggestion == nil { ForEach(ideas, id: \.self) { i in Button(i) { text = i; ask() } } }
                    Button { ask() } label: { HStack { Text(suggestion == nil ? "Suggest a change" : "Try again"); if task != nil { Spacer(); ProgressView() } } }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: { if suggestion == nil { Text("Claude reads this workout and your recent notes, then suggests a change. Sets you've finished are kept.") } }
                .disabled(task != nil)
                if let error { Text(error).foregroundStyle(.red) }
                if let s = suggestion {
                    Section("Suggestion") {
                        Text(s.message)
                        if let after = s.after { DiffList(before: s.before.entries.map { ($0.item.name, $0.text) }, after: after.entries.map { ($0.item.name, $0.text) }) }
                    }
                }
            }
            .navigationTitle("Adjust workout").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { if let after = suggestion?.after { apply(after); dismiss() } }.disabled(suggestion?.after == nil || task != nil)
                }
            }
            .onDisappear { task?.cancel() }
        }
    }

    private func ask() {
        let feedback = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard task == nil, !feedback.isEmpty else { return }
        typing = false; error = nil
        let before = workout.draft
        let next = messages + [ClaudeAPI.user(messages.isEmpty ? background + "\n\nWhat the user says now: " + feedback : feedback + "\nReturn the full list of remaining work again.")]
        task = Task {
            defer { task = nil }
            do {
                // Low effort: someone is standing in a gym waiting for this.
                let reply = try await ClaudeClient.send(system: WorkoutAdjustment.system, messages: next, schema: WorkoutAdjustment.schema, effort: "low")
                let a = try reply.decode(WorkoutAdjustment.self)
                messages = next + [reply.message]
                do { suggestion = (a.message, before, try workout.revised(a.remaining, reason: feedback, in: context)) }
                catch { suggestion = (a.message, before, nil) }  // advice with nothing to change, such as "stop here"
                text = ""
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }

    private var background: String {
        let since = Date.now.addingTimeInterval(-60 * 86_400)
        let past = (try? context.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.finishedAt != nil && $0.startedAt >= since }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))) ?? []
        let notes = past.flatMap { w in
            let day = w.startedAt.formatted(.iso8601.year().month().day())
            return (w.notes.isEmpty ? [] : ["\(day): \(w.notes)"]) + w.ordered.filter { !$0.note.isEmpty }.map { "\(day) \($0.name): \($0.note)" }
        }
        let planned = Set((Plan.active(in: context)?.days ?? []).flatMap { $0.items.map(\.name) })
        return """
        Workout in progress: \(workout.name), started \(Int(Date.now.timeIntervalSince(workout.startedAt) / 60)) minutes ago.
        \(Coach.describe(workout))
        About the user: \(UserDefaults.standard.string(forKey: Pref.about) ?? "")
        Notes from the last 60 days: \(notes.isEmpty ? "none" : "\n" + notes.prefix(40).joined(separator: "\n"))
        Exercises they have done before: \(ExerciseNames(context).logged.prefix(80).joined(separator: ", "))
        Exercises in their plan: \(planned.sorted().joined(separator: ", "))
        """
    }
}

/// Before and after, with words as well as colors.
struct DiffList: View {
    var before: [(name: String, text: String)]
    var after: [(name: String, text: String)]
    var body: some View {
        let lines = DiffLine.lines(before, after), same = lines.filter { $0.kind == .same }.count
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.filter { $0.kind != .same }.enumerated()), id: \.offset) { _, l in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: l.kind == .added ? "plus.circle.fill" : l.kind == .removed ? "minus.circle.fill" : "arrow.right.circle.fill")
                        .foregroundStyle(l.kind == .added ? Color.green : l.kind == .removed ? .red : .orange)
                        .accessibilityLabel(l.kind == .added ? "Add" : l.kind == .removed ? "Remove" : "Change")
                    VStack(alignment: .leading) {
                        Text(l.name).strikethrough(l.kind == .removed)
                        Text(l.kind == .changed ? "\(l.before)  →  \(l.after)" : l.before + l.after).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if DiffLine.reordered(before.map(\.name), after.map(\.name)) {
                Text("New order: " + after.map(\.name).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
            }
            if same > 0 { Text("\(same) unchanged").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct ProposalCard: View {
    var proposal: Proposal
    var busy: Bool
    var act: (Proposal.Status) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(proposal.title).font(.headline)
            Text(proposal.summary).font(.subheadline)
            details
            switch proposal.status {
            case .pending:
                HStack {
                    Button("Apply") { act(.applied) }.buttonStyle(.borderedProminent)
                    Button("Not now") { act(.dismissed) }.buttonStyle(.bordered)
                }
                .disabled(busy)
            case .applied:
                HStack { Label("Applied", systemImage: "checkmark.circle.fill").foregroundStyle(.green); Spacer(); Button("Undo") { act(.undone) }.disabled(busy) }
            case .dismissed: Text("Not applied").foregroundStyle(.secondary)
            case .undone: Text("Undone").foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).stroke(.tint.opacity(proposal.status == .pending ? 0.6 : 0)) }
    }

    @ViewBuilder private var details: some View {
        switch proposal.change {
        case .plan(let before, let after):
            ForEach(before.days.filter { d in !after.days.contains { $0.name == d.name } }, id: \.name) { d in Label("Remove \(d.name)", systemImage: "minus.circle.fill").foregroundStyle(.red) }
            ForEach(Array(after.days.enumerated()), id: \.offset) { _, d in
                let old = before.days.first { $0.name == d.name }
                if old != d {
                    Text(old == nil ? "New day: \(d.name)" : d.name).font(.subheadline.weight(.semibold))
                    DiffList(before: (old?.items ?? []).map { ($0.name, $0.targetText + ", rest \($0.rest)s") }, after: d.items.map { ($0.name, $0.targetText + ", rest \($0.rest)s") })
                }
            }
        case .workout(let before, let after):
            DiffList(before: before.entries.map { ($0.item.name, $0.text) }, after: after.entries.map { ($0.item.name, $0.text) })
        case .goals(let a, let b):
            DiffList(before: Self.rows(a), after: Self.rows(b))
        case .food(let changes):
            ForEach(Array(changes.enumerated()), id: \.offset) { _, c in
                let r = c.after ?? c.before!
                VStack(alignment: .leading, spacing: 2) {
                    Text((c.before == nil ? "Add " : c.after == nil ? "Remove " : "Change ") + r.name).font(.subheadline.weight(.semibold))
                    Text("\(r.meal), \(r.date.formatted(.dateTime.month().day()))").font(.caption).foregroundStyle(.secondary)
                    if let b = c.before, c.after != nil { HStack { Text("Before").font(.caption); MacroLine(macros: b.macros) }; HStack { Text("After").font(.caption); MacroLine(macros: r.macros) } } else { MacroLine(macros: r.macros) }
                }
            }
        }
    }
    static func rows(_ m: Macros) -> [(name: String, text: String)] {
        [("Calories", "\(Int(m.calories)) kcal"), ("Protein", "\(Int(m.protein)) g"), ("Carbs", "\(Int(m.carbs)) g"), ("Fat", "\(Int(m.fat)) g")]
    }
}
