import FitnessCore
import SwiftUI
import VisionKit

struct BarcodeView: View {
    var date: Date
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var product: Product?
    @State private var grams = 100.0
    @State private var meal = FoodEntry.currentMeal()
    @State private var status = "Point at a barcode"
    @State private var code: String?

    struct Product { var name: String; var per100g: Macros; var serving: Double? }

    var body: some View {
        NavigationStack {
            Group {
                if let product {
                    Form {
                        Text(product.name).font(.headline)
                        LabeledContent("Amount (g)") { TextField("100", value: $grams, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                        if let s = product.serving { Button("Use one serving, \(Int(s)) g") { grams = s } }
                        MacroLine(macros: product.per100g * (grams / 100))
                        Picker("Meal", selection: $meal) { ForEach(FoodEntry.meals, id: \.self) { Text($0) } }
                        Text("From Open Food Facts, which anyone can edit. Check it against the label.").font(.footnote).foregroundStyle(.secondary)
                    }
                } else if DataScannerViewController.isSupported, DataScannerViewController.isAvailable {
                    Scanner { c in if code != c { code = c; Task { await lookUp(c) } } }
                        .overlay(alignment: .bottom) { Text(status).padding(10).background(.ultraThinMaterial, in: .capsule).padding() }
                } else { ContentUnavailableView("Scanner unavailable", systemImage: "barcode.viewfinder", description: Text("Allow camera access in the Settings app.")) }
            }
            .navigationTitle("Scan barcode").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if let product {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Log") {
                            context.insert(FoodEntry(date: date, meal: meal, name: "\(product.name), \(Int(grams)) g", macros: product.per100g * (grams / 100)))
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    private func lookUp(_ code: String) async {
        guard code.allSatisfy(\.isNumber) else { return }
        status = "Looking up \(code)"
        var r = URLRequest(url: URL(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json?fields=product_name,brands,nutriments,serving_quantity")!)
        r.setValue("FitLog/1.0 (personal iOS app)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, _) = try await URLSession.shared.data(for: r)
            let p = try JSONDecoder().decode(JSONValue.self, from: data)["product"]
            func n(_ key: String) -> Double? { number(p?["nutriments"]?[key]) }
            guard let kcal = n("energy-kcal_100g") else { status = "Not found. Try another, or enter it by hand"; return }
            let name = [p?["brands"]?.string, p?["product_name"]?.string].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            product = Product(name: name.isEmpty ? "Product \(code)" : name,
                              per100g: Macros(calories: kcal, protein: n("proteins_100g") ?? 0, carbs: n("carbohydrates_100g") ?? 0, fat: n("fat_100g") ?? 0),
                              serving: number(p?["serving_quantity"]).flatMap { $0 > 0 ? $0 : nil })
            grams = product?.serving ?? 100
        } catch { status = "Lookup failed. Check your connection"; self.code = nil }
    }
    private func number(_ v: JSONValue?) -> Double? {
        switch v { case .int(let i): Double(i); case .double(let d): d; case .string(let s): Double(s); default: nil }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    var found: (String) -> Void
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let c = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce])], isHighlightingEnabled: true)
        c.delegate = context.coordinator
        try? c.startScanning()
        return c
    }
    func updateUIViewController(_ c: DataScannerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(found: found) }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let b) in items { if let v = b.payloadStringValue { found(v) } }
        }
    }
}
