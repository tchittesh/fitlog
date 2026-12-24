import SwiftUI

struct CoachView: View {
    @Environment(Coach.self) private var coach
    @Environment(HealthService.self) private var health
    @Environment(\.modelContext) private var context
    @State private var text = ""
    @State private var confirmReset = false
    private let ideas = ["How is my training going this month?", "Which lifts are stalling, and what should I change?", "My elbows hurt. Can you adjust my plan?", "Am I losing weight at the right pace?"]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if coach.bubbles.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Ask about your training or food. Claude reads the parts of your log it needs, and can suggest changes for you to apply.").foregroundStyle(.secondary)
                                ForEach(ideas, id: \.self) { i in Button(i) { send(i) }.buttonStyle(.bordered).multilineTextAlignment(.leading) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(coach.bubbles) { b in
                            if !b.text.isEmpty { Text(LocalizedStringKey(b.text)).textSelection(.enabled).padding(12)
                                .background(b.isUser ? Color.accentColor.opacity(0.18) : Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
                                .frame(maxWidth: .infinity, alignment: b.isUser ? .trailing : .leading) }
                            ForEach(b.proposals) { p in ProposalCard(proposal: p, busy: coach.isThinking) { coach.act(on: p.id, $0, context: context) } }
                        }
                        if !coach.canPropose { Text("To let the coach suggest changes you can apply, start a new chat.").font(.footnote).foregroundStyle(.secondary) }
                        if coach.isThinking { HStack { ProgressView(); Text(coach.status).foregroundStyle(.secondary); Spacer() } }
                        if let e = coach.error { Text(e).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: coach.bubbles.count, initial: true) { withAnimation { proxy.scrollTo("end") } }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(alignment: .bottom) {
                    TextField("Ask your coach", text: $text, axis: .vertical).lineLimit(1...5).padding(10).background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 18))
                    Button("Send", systemImage: "arrow.up.circle.fill") { send(text) }.labelStyle(.iconOnly).font(.title)
                        .disabled(coach.isThinking || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
            .navigationTitle("Coach").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("New chat", systemImage: "square.and.pencil") { confirmReset = true }.disabled(coach.bubbles.isEmpty || coach.isThinking) }
            .confirmationDialog("Start a new chat? This one will be deleted.", isPresented: $confirmReset, titleVisibility: .visible) { Button("New chat", role: .destructive) { coach.reset() } }
        }
    }
    private func send(_ message: String) {
        guard !coach.isThinking else { return }
        text = ""
        Task { if await !coach.send(message, context: context, health: health) { text = message } }
    }
}
