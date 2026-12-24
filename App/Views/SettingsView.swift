import FitnessCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(StravaService.self) private var strava
    @AppStorage(Pref.calories) private var calories = 2000.0
    @AppStorage(Pref.protein) private var protein = 120.0
    @AppStorage(Pref.carbs) private var carbs = 230.0
    @AppStorage(Pref.fat) private var fat = 65.0
    @AppStorage(Pref.bodyFat) private var bodyFat = 22.0
    @AppStorage(Pref.about) private var about = ""
    @AppStorage(Pref.shareStrava) private var shareStrava = true
    @State private var claudeKey = Secret.claudeKey.value ?? ""
    @State private var stravaID = Secret.stravaClientID.value ?? ""
    @State private var stravaSecret = Secret.stravaClientSecret.value ?? ""
    @State private var importing = false
    @State private var busy = false
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    goal("Calories", $calories, "kcal"); goal("Protein", $protein, "g"); goal("Carbs", $carbs, "g"); goal("Fat", $fat, "g")
                } header: { Text("Daily goals") } footer: {
                    Text("These macros add up to \(Int(protein * 4 + carbs * 4 + fat * 9)) kcal.")
                }
                Section {
                    goal("Body fat", $bodyFat, "%")
                    TextField("Goals, injuries, schedule", text: $about, axis: .vertical).lineLimit(2...8)
                } header: { Text("About you") } footer: { Text("Body fat and your logged weight set the calorie burn estimate. The coach reads the text, so mention injuries and goals.") }
                Section {
                    SecureField("API key", text: $claudeKey).textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("Claude") } footer: {
                    Text("Kept in this iPhone's Keychain. Meal photos, and the parts of your log the coach looks up, are sent to Anthropic and billed to this key.")
                }
                Section {
                    if strava.isConnected {
                        Button("Sync now") { run { "Added \(try await strava.sync(into: context)) activities." } }
                        Toggle("Let the coach read Strava activities", isOn: $shareStrava)
                        Button("Disconnect", role: .destructive) { strava.disconnect() }
                    } else {
                        TextField("Client ID", text: $stravaID).keyboardType(.numberPad)
                        SecureField("Client secret", text: $stravaSecret)
                        Button("Connect Strava") { saveSecrets(); run { try await strava.connect(); return "Connected. Added \(try await strava.sync(into: context)) activities." } }
                            .disabled(stravaID.isEmpty || stravaSecret.isEmpty)
                        Link("Create a Strava API app", destination: URL(string: "https://www.strava.com/settings/api")!)
                    }
                } header: { Text("Strava") } footer: {
                    Text(strava.isConnected ? "When this is on, activities the coach looks up are sent to Anthropic. Strava's rules on using its data with AI are unclear." : "In your Strava API app, set the Authorization Callback Domain to localhost.")
                }
                Section { Button("Import JEFIT history (CSV)") { importing = true } } footer: { Text("Export the file from your JEFIT account first. Importing again updates earlier JEFIT imports without creating duplicates.") }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView() } }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onDisappear(perform: saveSecrets)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
                run {
                    let url = try result.get()
                    guard url.startAccessingSecurityScopedResource() else { throw AppError("Couldn't open that file.") }
                    defer { url.stopAccessingSecurityScopedResource() }
                    let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
                    guard !JefitCSV.parse(text).isEmpty else { throw AppError("No exercise logs were found in that file.") }
                    let n = History.importJefit(text, into: context)
                    return "Added \(n.added) workouts, updated \(n.updated)."
                }
            }
            .errorAlert($error)
            .alert(message ?? "", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("OK") {} }
        }
    }
    private func goal(_ name: String, _ value: Binding<Double>, _ unit: String) -> some View {
        LabeledContent(name) { HStack { TextField("0", value: value, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing); Text(unit).foregroundStyle(.secondary) } }
    }
    private func saveSecrets() {
        func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        Secret.claudeKey.value = clean(claudeKey); Secret.stravaClientID.value = clean(stravaID); Secret.stravaClientSecret.value = clean(stravaSecret)
    }
    private func run(_ work: @escaping @MainActor () async throws -> String) {
        busy = true
        Task {
            defer { busy = false }
            do { message = try await work() } catch { self.error = error.localizedDescription }
        }
    }
}
