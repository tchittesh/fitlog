import FitnessCore
import SwiftUI

@MainActor @Observable
final class MealAnalyzer {
    private(set) var estimate: FoodEstimate?
    private(set) var isWorking = false
    var error: String?
    private var messages: [JSONValue] = []

    func start(_ input: MealInput) async {
        var parts: [String] = []
        if !input.text.isEmpty { parts.append(input.text) }
        if let s = input.scale { parts.append(s.prompt) } else if input.image != nil { parts.append("No scale measurements are available for this photo.") }
        parts.append("Estimate the macros.")
        await ask(ClaudeAPI.user(parts.joined(separator: "\n\n"), jpegBase64: input.image?.jpeg(maxEdge: 1568)?.base64EncodedString()))
    }

    @discardableResult
    func correct(_ text: String) async -> Bool { await ask(ClaudeAPI.user(text)) }

    @discardableResult
    private func ask(_ message: JSONValue) async -> Bool {
        isWorking = true; error = nil
        defer { isWorking = false }
        do {
            let reply = try await ClaudeClient.send(system: FoodEstimate.system, messages: messages + [message], schema: FoodEstimate.schema)
            estimate = try reply.decode(FoodEstimate.self)
            messages += [message, reply.message]  // only kept once the answer is usable
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
}

extension UIImage {
    func jpeg(maxEdge: CGFloat) -> Data? {
        let k = min(1, maxEdge / max(size.width, size.height))
        let target = CGSize(width: (size.width * k).rounded(), height: (size.height * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in draw(in: CGRect(origin: .zero, size: target)) }.jpegData(compressionQuality: 0.8)
    }
}

struct MealReview: View {
    var input: MealInput
    var date: Date
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var analyzer = MealAnalyzer()
    @State private var meal = FoodEntry.currentMeal()
    @State private var correction = ""
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            List {
                if let image = input.image {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 220).frame(maxWidth: .infinity).listRowInsets(.init())
                }
                if input.image != nil, input.scale == nil { Label("No scale in this photo, so portions are a rougher guess.", systemImage: "ruler").font(.footnote).foregroundStyle(.secondary) }
                if let e = analyzer.estimate {
                    Section(e.title) {
                        LabeledContent("Total") { Text("\(Int(e.total.calories)) kcal").font(.title3.bold()) }
                        MacroLine(macros: e.total)
                        Picker("Meal", selection: $meal) { ForEach(FoodEntry.meals, id: \.self) { Text($0) } }
                    }
                    if !e.questions.isEmpty {
                        Section("Claude wants to know") {
                            ForEach(e.questions, id: \.self) { q in Button(q) { prefill("\(q) ") }.foregroundStyle(.primary) }
                        }
                    }
                    ForEach(Array(e.items.enumerated()), id: \.offset) { _, item in
                        Section {
                            VStack(alignment: .leading) {
                                HStack { Text(item.name).font(.headline); Spacer(); Text("\(Int(item.grams)) g").monospacedDigit() }
                                MacroLine(macros: item.macros)
                            }
                            ForEach(Array(item.evidence.enumerated()), id: \.offset) { _, ev in
                                Button { prefill("\(item.name): you said “\(ev.claim)” Actually, ") } label: {
                                    Label { Text(ev.claim).font(.subheadline).foregroundStyle(.primary) } icon: { Image(systemName: ev.basis.icon).foregroundStyle(ev.basis == .assumed ? .orange : .secondary) }
                                }
                                .accessibilityHint("Corrects this. Based on: \(ev.basis.rawValue)")
                            }
                        } footer: { Text("\(item.confidence.rawValue.capitalized) confidence. Tap a line to correct it.") }
                    }
                }
                if analyzer.isWorking { HStack { ProgressView(); Text(analyzer.estimate == nil ? "Estimating" : "Updating the estimate").foregroundStyle(.secondary) } }
                if let error = analyzer.error {
                    Text(error).foregroundStyle(.red)
                    if analyzer.estimate == nil { Button("Try again") { Task { await analyzer.start(input) } } }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) {
                if analyzer.estimate != nil {
                    HStack(alignment: .bottom) {
                        TextField("Correct anything, such as “half that rice”", text: $correction, axis: .vertical).lineLimit(1...5).focused($typing)
                            .padding(10).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 18))
                        Button("Send correction", systemImage: "arrow.up.circle.fill", action: send).labelStyle(.iconOnly).font(.title)
                            .disabled(analyzer.isWorking || correction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal).padding(.vertical, 8).background(.bar)
                }
            }
            .navigationTitle("Meal estimate").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Log", action: log).disabled(analyzer.isWorking || analyzer.estimate?.items.isEmpty != false) }
            }
            .task { if analyzer.estimate == nil { await analyzer.start(input) } }
            .interactiveDismissDisabled(analyzer.estimate != nil)
        }
    }
    private func prefill(_ s: String) { correction = s; typing = true }
    private func send() {
        let text = correction
        correction = ""; typing = false
        Task { if await !analyzer.correct(text) { correction = text } }
    }
    private func log() {
        guard let e = analyzer.estimate else { return }
        let thumb = input.image?.jpeg(maxEdge: 400)
        for item in e.items { context.insert(FoodEntry(date: date, meal: meal, name: "\(item.name), \(Int(item.grams)) g", macros: item.macros, photo: thumb)) }
        dismiss()
    }
}

private extension FoodEstimate.Evidence.Basis {
    var icon: String {
        switch self { case .seen: "eye"; case .measured: "ruler"; case .assumed: "questionmark.circle"; case .user: "person.fill.checkmark" }
    }
}

struct DescribeMeal: View {
    var date: Date
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var submitted = false
    var body: some View {
        if submitted { MealReview(input: MealInput(text: text), date: date) } else {
            NavigationStack {
                Form { TextField("Two eggs, buttered toast and a latte", text: $text, axis: .vertical).lineLimit(4...10) }
                    .navigationTitle("Describe meal").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                        ToolbarItem(placement: .confirmationAction) { Button("Estimate") { submitted = true }.disabled(text.isEmpty) }
                    }
            }
        }
    }
}
