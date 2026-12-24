import FitnessCore
import PhotosUI
import SwiftData
import SwiftUI

struct FoodView: View {
    @State private var day = Calendar.current.startOfDay(for: .now)
    var body: some View {
        NavigationStack {
            FoodDay(day: day)
                .navigationTitle(Calendar.current.isDateInToday(day) ? "Food" : day.formatted(.dateTime.weekday().month().day()))
                .toolbar {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        Button("Previous day", systemImage: "chevron.left") { move(-1) }
                        Button("Next day", systemImage: "chevron.right") { move(1) }.disabled(Calendar.current.isDateInToday(day))
                    }
                }
        }
    }
    private func move(_ n: Int) { day = Calendar.current.date(byAdding: .day, value: n, to: day)! }
}

private struct FoodDay: View {
    var day: Date
    @Environment(\.modelContext) private var context
    @Query private var foods: [FoodEntry]
    @AppStorage(Pref.calories) private var calories = 2000.0
    @AppStorage(Pref.protein) private var protein = 120.0
    @AppStorage(Pref.carbs) private var carbs = 230.0
    @AppStorage(Pref.fat) private var fat = 65.0
    @State private var sheet: Sheet?
    @State private var camera = false
    @State private var libraryItem: PhotosPickerItem?
    @State private var pickingPhoto = false
    @State private var captured: MealInput?

    enum Sheet: Identifiable {
        case analyze(MealInput), describe, manual(FoodEntry?), recent, barcode
        var id: String {
            switch self { case .analyze: "a"; case .describe: "d"; case .manual: "m"; case .recent: "r"; case .barcode: "b" }
        }
    }

    init(day: Date) {
        self.day = day
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        _foods = Query(filter: #Predicate { $0.date >= day && $0.date < end }, sort: \.date)
    }

    /// New entries land on the day being viewed, at the current time of day.
    private var entryDate: Date {
        let t = Calendar.current.dateComponents([.hour, .minute], from: .now)
        return Calendar.current.date(bySettingHour: t.hour!, minute: t.minute!, second: 0, of: day) ?? day
    }

    var body: some View {
        List {
            Section { MacroBars(eaten: foods.reduce(Macros()) { $0 + $1.macros }, goal: Macros(calories: calories, protein: protein, carbs: carbs, fat: fat)) }
            ForEach(FoodEntry.meals, id: \.self) { meal in
                let rows = foods.filter { $0.meal == meal }
                if !rows.isEmpty {
                    Section(meal) {
                        ForEach(rows) { f in
                            Button { sheet = .manual(f) } label: {
                                HStack {
                                    if let p = f.photo, let ui = UIImage(data: p) { Image(uiImage: ui).resizable().scaledToFill().frame(width: 44, height: 44).clipShape(.rect(cornerRadius: 8)) }
                                    VStack(alignment: .leading) { Text(f.name).foregroundStyle(.primary); MacroLine(macros: f.macros) }
                                }
                            }
                        }
                        .onDelete { for i in $0 { context.delete(rows[i]) } }
                    }
                }
            }
            if foods.isEmpty { ContentUnavailableView("Nothing logged", systemImage: "fork.knife", description: Text("Take a photo, describe a meal, or scan a barcode.")) }
        }
        .toolbar {
            Menu("Add food", systemImage: "plus") {
                Button("Take photo", systemImage: "camera") { camera = true }
                Button("Choose photo", systemImage: "photo") { pickingPhoto = true }
                Button("Describe meal", systemImage: "text.bubble") { sheet = .describe }
                Button("Scan barcode", systemImage: "barcode.viewfinder") { sheet = .barcode }
                Button("Recent foods", systemImage: "clock") { sheet = .recent }
                Button("Enter macros", systemImage: "square.and.pencil") { sheet = .manual(nil) }
            }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $libraryItem, matching: .images)
        .onChange(of: libraryItem) {
            guard let item = libraryItem else { return }
            libraryItem = nil
            Task { if let d = try? await item.loadTransferable(type: Data.self), let ui = UIImage(data: d) { sheet = .analyze(MealInput(image: ui)) } }
        }
        .fullScreenCover(isPresented: $camera, onDismiss: { if let c = captured { captured = nil; sheet = .analyze(c) } }) {
            MealCamera { captured = $0; camera = false }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .analyze(let input): MealReview(input: input, date: entryDate)
            case .describe: DescribeMeal(date: entryDate)
            case .manual(let f): FoodForm(existing: f, date: entryDate)
            case .recent: RecentFoods(date: entryDate)
            case .barcode: BarcodeView(date: entryDate)
            }
        }
    }
}

struct FoodForm: View {
    var existing: FoodEntry?
    var date: Date
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var meal = FoodEntry.currentMeal()
    @State private var m = Macros()
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Picker("Meal", selection: $meal) { ForEach(FoodEntry.meals, id: \.self) { Text($0) } }
                number("Calories", $m.calories); number("Protein (g)", $m.protein); number("Carbs (g)", $m.carbs); number("Fat (g)", $m.fat)
            }
            .navigationTitle(existing == nil ? "Enter macros" : "Edit food").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(name.isEmpty) }
            }
            .onAppear { if let e = existing { name = e.name; meal = e.meal; m = e.macros } }
        }
    }
    private func number(_ label: String, _ v: Binding<Double>) -> some View {
        LabeledContent(label) { TextField("0", value: v, format: .number.precision(.fractionLength(0...1))).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
    }
    private func save() {
        if let e = existing {
            e.name = name; e.meal = meal; e.calories = m.calories; e.protein = m.protein; e.carbs = m.carbs; e.fat = m.fat
        } else { context.insert(FoodEntry(date: date, meal: meal, name: name, macros: m)) }
        dismiss()
    }
}

struct RecentFoods: View {
    var date: Date
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var foods: [FoodEntry]
    @State private var search = ""
    init(date: Date) {
        self.date = date
        var d = FetchDescriptor<FoodEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        d.fetchLimit = 500
        _foods = Query(d)
    }
    var body: some View {
        NavigationStack {
            List(unique) { f in
                Button {
                    context.insert(FoodEntry(date: date, meal: FoodEntry.currentMeal(), name: f.name, macros: f.macros))
                    dismiss()
                } label: { VStack(alignment: .leading) { Text(f.name).foregroundStyle(.primary); MacroLine(macros: f.macros) } }
            }
            .searchable(text: $search)
            .navigationTitle("Recent foods").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
    private var unique: [FoodEntry] {
        var seen = Set<String>()
        return foods.filter { (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) && seen.insert("\($0.name)|\(Int($0.calories))").inserted }
    }
}
