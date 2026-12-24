import FitnessCore
import SwiftUI

enum Guides {
    static let library: GuideLibrary? = Bundle.main.url(forResource: "guides", withExtension: "json")
        .flatMap { try? JSONDecoder().decode(GuideLibrary.self, from: Data(contentsOf: $0)) }

    /// Bundled first, then saved from an earlier visit, then downloaded and saved.
    static func photo(_ image: String) async -> UIImage? {
        let file = "guide__" + image.replacingOccurrences(of: "/", with: "__")
        if let url = Bundle.main.url(forResource: file, withExtension: nil), let ui = UIImage(contentsOfFile: url.path) { return ui }
        let saved = URL.cachesDirectory.appending(path: file)
        if let ui = UIImage(contentsOfFile: saved.path) { return ui }
        guard let url = library?.photoURL(image), let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, let ui = UIImage(data: data) else { return nil }
        try? data.write(to: saved, options: .atomic)
        return ui
    }
}

struct ExerciseGuideView: View {
    var name: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var photos: [UIImage] = []
    @State private var loading = true
    @State private var playing = true

    var body: some View {
        let guide = Guides.library?.guide(name)
        NavigationStack {
            List {
                if let guide, !guide.images.isEmpty {
                    Section { preview(guide) } footer: { if guide.isStandIn { Text("Photos and steps are for “\(guide.shown)”, the closest match.") } }
                }
                if let tips = guide?.tips, !tips.isEmpty {
                    Section("Key points") { ForEach(tips, id: \.self) { Label($0, systemImage: "checkmark") } }
                }
                Section { Link(destination: GuideLibrary.videoSearch(name)) { Label("Watch videos on YouTube", systemImage: "play.rectangle.fill") } }
                if let steps = guide?.steps, !steps.isEmpty {
                    Section("Step by step") {
                        ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                            HStack(alignment: .firstTextBaseline) { Text("\(i + 1)").bold().foregroundStyle(.secondary).frame(width: 22, alignment: .leading); Text(s) }
                                .accessibilityElement(children: .combine)
                        }
                    }
                }
                if guide == nil { Text("There's no written guide for this one yet. The video link should help.").foregroundStyle(.secondary) }
            }
            .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task {
                var loaded: [UIImage] = []
                for image in guide?.images ?? [] { if let p = await Guides.photo(image) { loaded.append(p) } }
                photos = loaded; loading = false
                if reduceMotion { playing = false }
            }
        }
    }

    @ViewBuilder private func preview(_ guide: GuideLibrary.Guide) -> some View {
        if photos.isEmpty {
            Group { if loading { ProgressView() } else { Text("Couldn't load the photos. Check your connection.").foregroundStyle(.secondary) } }
                .frame(maxWidth: .infinity, minHeight: 200)
        } else if playing, photos.count > 1 {
            // Start and finish, back and forth, like a two-frame GIF.
            TimelineView(.periodic(from: .now, by: 1.1)) { t in
                let i = Int(t.date.timeIntervalSinceReferenceDate / 1.1) % photos.count
                ZStack {
                    ForEach(photos.indices, id: \.self) { n in Image(uiImage: photos[n]).resizable().scaledToFit().opacity(n == i ? 1 : 0) }
                }
                .overlay(alignment: .topLeading) { caption(i) }
            }
            .modifier(PhotoFrame(name: name)).onTapGesture { playing = false }
        } else {
            VStack(spacing: 4) {
                ForEach(photos.indices, id: \.self) { n in Image(uiImage: photos[n]).resizable().scaledToFit().overlay(alignment: .topLeading) { caption(n) } }
            }
            .modifier(PhotoFrame(name: name)).onTapGesture { playing = true }
        }
    }
    private func caption(_ i: Int) -> some View {
        Text(i == 0 ? "Start" : "Finish").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4).background(.regularMaterial, in: .capsule).padding(8)
    }
    private struct PhotoFrame: ViewModifier {
        var name: String
        func body(content: Content) -> some View {
            content.listRowInsets(.init()).accessibilityElement(children: .ignore)
                .accessibilityLabel("Photos of the start and finish of \(name)").accessibilityHint("Tap to pause or play")
        }
    }
}

/// An info button that opens the guide.
struct GuideButton: View {
    var name: String
    @State private var show = false
    var body: some View {
        Button("How to do \(name)", systemImage: "info.circle") { show = true }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .sheet(isPresented: $show) { ExerciseGuideView(name: name) }
            // Section headers would otherwise put the button and the whole guide in capitals.
            .textCase(nil)
    }
}
