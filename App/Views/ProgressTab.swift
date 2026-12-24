import Charts
import FitnessCore
import SwiftData
import SwiftUI

/// Chart colors checked for color-blind separation in light and dark. A color always means the same thing.
extension Color {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { t in
            let v = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    static let chartBlue = pair(0x257de0, 0x338ced), chartOrange = pair(0xf47230, 0xe76624), chartAqua = pair(0x00b894, 0x00a888)
}

private enum Span: String, CaseIterable, Identifiable {
    case month = "Month", quarter = "3 months", year = "Year"
    var id: Self { self }
    var days: Int { switch self { case .month: 30; case .quarter: 91; case .year: 365 } }
    /// Longer spans show weekly averages.
    var unit: Calendar.Component { self == .month ? .day : .weekOfYear }
}

private struct Point: Identifiable, Equatable { var date: Date; var value: Double; var series = ""; var id: String { "\(date.timeIntervalSince1970)\(series)" } }

/// Everything the page draws, worked out once per refresh.
@MainActor private struct Summary {
    var book = EnergyBook()
    var eaten: [Point] = [], burned: [Point] = [], balance: [Point] = [], protein: [Point] = [], steps: [Point] = []
    var weights: [Point] = [], trend: [Point] = [], sessions: [Point] = [], miles: [Point] = [], muscles: [(MuscleGroup, Double)] = []
    var weeks = 1.0

    init() {}
    init(_ span: Span, context: ModelContext, health: HealthService) {
        book = EnergyBook(days: span.days, context: context, health: health)
        let cal = Calendar.current
        func start(_ d: Date) -> Date { cal.dateInterval(of: span.unit, for: d)!.start }
        func week(_ d: Date) -> Date { cal.dateInterval(of: .weekOfYear, for: d)!.start }
        func average(_ rows: [(Date, Double)]) -> [Point] {
            Dictionary(grouping: rows) { start($0.0) }.map { Point(date: $0, value: $1.reduce(0) { $0 + $1.1 } / Double($1.count)) }.sorted { $0.date < $1.date }
        }
        let done = book.complete
        eaten = average(done.map { ($0.date, $0.eaten.calories) }); burned = average(done.map { ($0.date, $0.burned) })
        balance = average(done.map { ($0.date, $0.balance) }); protein = average(done.map { ($0.date, $0.eaten.protein) })
        let first = book.days.first?.date ?? .now
        steps = average(health.stepsByDay.filter { $0.key >= first && !cal.isDateInToday($0.key) }.map { ($0.key, Double($0.value)) })
        weights = book.weights.map { Point(date: $0.date, value: $0.pounds) }
        trend = weights.map { p in
            let near = weights.filter { $0.date <= p.date && $0.date > p.date.addingTimeInterval(-7 * 86_400) }
            return Point(date: p.date, value: near.reduce(0) { $0 + $1.value } / Double(near.count))
        }
        var counts: [Date: [String: Double]] = [:], dist: [Date: Double] = [:], sets: [MuscleGroup: Double] = [:]
        for w in book.workouts {
            counts[week(w.startedAt), default: [:]]["Lifting", default: 0] += 1
            for e in w.exercises { if let g = Self.group(e.name) { sets[g, default: 0] += Double(e.sets.filter(\.done).count) } }
        }
        for a in book.activities {
            let kind = a.type.contains("Run") ? "Running" : a.type == "Volleyball" || a.type == "BeachVolleyball" ? "Volleyball" : nil
            if let kind { counts[week(a.start), default: [:]][kind, default: 0] += 1 }
            if kind == "Running" { dist[week(a.start), default: 0] += (a.meters ?? 0) / 1609.344 }
        }
        sessions = counts.flatMap { d, c in c.map { Point(date: d, value: $1, series: $0) } }.sorted { ($0.date, $0.series) < ($1.date, $1.series) }
        miles = dist.map { Point(date: $0, value: $1) }.sorted { $0.date < $1.date }
        // Counts from the first logged workout, so a short history isn't watered down.
        let from = max(first, book.workouts.first?.startedAt ?? first)
        weeks = max(1, Date.now.timeIntervalSince(from) / (7 * 86_400))
        muscles = MuscleGroup.allCases.map { ($0, (sets[$0] ?? 0) / weeks) }
    }
    private static let listed = Dictionary(PlanImporter.catalog.compactMap { c in MuscleGroup(muscle: c.muscle).map { (c.name, $0) } }, uniquingKeysWith: { a, _ in a })
    private static func group(_ name: String) -> MuscleGroup? { MuscleGroup.guess(name) ?? listed[name] }
}

struct ProgressTab: View {
    @Environment(HealthService.self) private var health
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<ExerciseEntry> { $0.workout?.finishedAt != nil }, sort: \ExerciseEntry.date, order: .reverse) private var entries: [ExerciseEntry]
    @Query(sort: \WeightEntry.date) private var weighIns: [WeightEntry]
    @AppStorage(Pref.calories) private var goal = 2000.0
    @AppStorage(Pref.protein) private var proteinGoal = 120.0
    @State private var span = Span.month
    @State private var data = Summary()
    @State private var logWeight = false
    @State private var showMaintenance = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Period", selection: $span) { ForEach(Span.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    tiles
                }
                weightSection
                Section { MaintenanceRow(book: data.book) { showMaintenance = true } }
                foodSections
                trainingSections
                Section("Exercises") {
                    if entries.isEmpty { Text("Finish a workout or import your JEFIT history in Settings.").foregroundStyle(.secondary) }
                    ForEach(names, id: \.self) { n in NavigationLink(n) { ExerciseHistoryView(name: n) } }
                }
            }
            .navigationTitle("Progress")
            .toolbar { Button("Log weight", systemImage: "scalemass") { logWeight = true } }
            .sheet(isPresented: $logWeight, onDismiss: reload) { WeightLog() }
            .sheet(isPresented: $showMaintenance) { MaintenanceView(progress: data.book.maintenance, estimate: data.book.burnEstimate) }
            .onAppear(perform: reload)
            .onChange(of: span, reload)
            .onChange(of: health.stepsByDay, reload)
            .onChange(of: weighIns.map(\.pounds), reload)
        }
    }
    private func reload() { data = Summary(span, context: context, health: health) }

    /// Over days, not weeks, so every number on the page agrees.
    private func mean(_ value: KeyPath<DayEnergy, Double>) -> Double {
        let done = data.book.complete
        return done.reduce(0) { $0 + $1[keyPath: value] } / Double(max(1, done.count))
    }

    private var tiles: some View {
        let done = data.book.complete, n = Double(max(1, done.count))
        let trained = Double(data.sessions.filter { $0.series == "Lifting" }.reduce(0) { $0 + $1.value })
        return Grid(horizontalSpacing: 16, verticalSpacing: 14) {
            GridRow {
                tile("Weight change", data.trend.count > 1 ? signed(data.trend.last!.value - data.trend[0].value, "lb", 1) : "–")
                tile("Average balance", done.isEmpty ? "–" : signed(done.reduce(0) { $0 + $1.balance } / n, "kcal a day", 0))
            }
            GridRow {
                tile("Average protein", done.isEmpty ? "–" : "\(Int(done.reduce(0) { $0 + $1.eaten.protein } / n)) g a day")
                tile("Lifting", trained == 0 ? "–" : "\((trained / data.weeks).formatted(.number.precision(.fractionLength(1)))) a week")
            }
        }
        .padding(.vertical, 4)
    }
    private func tile(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(name).font(.caption).foregroundStyle(.secondary); Text(value).font(.headline).monospacedDigit() }
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
    private func signed(_ v: Double, _ unit: String, _ digits: Int) -> String {
        v.formatted(.number.precision(.fractionLength(digits)).sign(strategy: .always(includingZero: false))) + " " + unit
    }

    private var weightSection: some View {
        Section {
            if data.weights.isEmpty {
                Text("Log your weight a few mornings a week, or let FitLog read it from the Health app.").foregroundStyle(.secondary)
                Button("Log weight") { logWeight = true }
            } else {
                ChartCard(title: "Weight", unit: "lb", digits: 1, points: data.trend, span: span, byDay: true) {
                    ForEach(data.weights) { PointMark(x: .value("Date", $0.date), y: .value("Weight", $0.value)).symbolSize(18).foregroundStyle(Color.secondary.opacity(0.5)) }
                    ForEach(data.trend) { LineMark(x: .value("Date", $0.date), y: .value("Trend", $0.value)).lineStyle(.init(lineWidth: 2)).foregroundStyle(Color.chartBlue) }
                }
                Text("Dots are weigh-ins. The line is the 7-day average.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var foodSections: some View {
        if data.eaten.isEmpty {
            Section("Food and calories") { Text("After you've logged a full day of food, calories, protein and your surplus or deficit show up here.").foregroundStyle(.secondary) }
        } else {
            Section {
                ChartCard(title: "Eaten and burned", unit: "kcal", points: data.eaten, other: data.burned, names: ("eaten", "burned"), span: span, overall: mean(\.eaten.calories), otherOverall: mean(\.burned), goal: goal) {
                    ForEach(data.eaten) { BarMark(x: .value("Date", $0.date, unit: span.unit), y: .value("Calories", $0.value), width: .ratio(0.7)).cornerRadius(3).foregroundStyle(by: .value("Series", "Eaten")) }
                    ForEach(data.burned) { LineMark(x: .value("Date", $0.date, unit: span.unit), y: .value("Calories", $0.value)).lineStyle(.init(lineWidth: 2)).foregroundStyle(by: .value("Series", "Burned (estimate)")) }
                    RuleMark(y: .value("Goal", goal)).lineStyle(.init(lineWidth: 1, dash: [4])).foregroundStyle(Color.secondary)
                }
                .chartForegroundStyleScale(["Eaten": Color.chartBlue, "Burned (estimate)": .chartOrange])
            }
            Section {
                ChartCard(title: "Surplus or deficit", unit: "kcal", points: data.balance, span: span, signed: true, overall: mean(\.balance)) {
                    ForEach(data.balance) { BarMark(x: .value("Date", $0.date, unit: span.unit), y: .value("Balance", $0.value), width: .ratio(0.7)).cornerRadius(3).foregroundStyle($0.value > 0 ? Color.chartOrange : .chartBlue) }
                    RuleMark(y: .value("Even", 0)).lineStyle(.init(lineWidth: 1)).foregroundStyle(Color.secondary)
                }
                let total = data.book.complete.reduce(0) { $0 + $1.balance }
                Text("Below zero is a deficit. Over \(data.book.complete.count) fully logged \(data.book.complete.count == 1 ? "day" : "days"), that adds up to \(signed(total, "kcal", 0)), or about \(signed(total / Energy.kcalPerPound, "lb", 1)).").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                ChartCard(title: "Protein", unit: "g", points: data.protein, span: span, overall: mean(\.eaten.protein), goal: proteinGoal) {
                    ForEach(data.protein) { BarMark(x: .value("Date", $0.date, unit: span.unit), y: .value("Protein", $0.value), width: .ratio(0.7)).cornerRadius(3).foregroundStyle(Color.chartBlue) }
                    RuleMark(y: .value("Goal", proteinGoal)).lineStyle(.init(lineWidth: 1, dash: [4])).foregroundStyle(Color.secondary)
                }
            }
        }
    }

    @ViewBuilder private var trainingSections: some View {
        if !data.sessions.isEmpty {
            Section("Sessions per week") {
                Chart(data.sessions) { BarMark(x: .value("Week", $0.date, unit: .weekOfYear), y: .value("Sessions", $0.value), width: .ratio(0.7)).foregroundStyle(by: .value("Type", $0.series)) }
                    .chartForegroundStyleScale(["Lifting": Color.chartBlue, "Running": .chartOrange, "Volleyball": .chartAqua])
                    .chartXScale(domain: ChartRange.domain(span.days, .weekOfYear)).frame(height: 170)
            }
        }
        if data.muscles.contains(where: { $0.1 > 0 }) {
            Section {
                Chart(data.muscles, id: \.0) { g, n in
                    BarMark(x: .value("Sets", n), y: .value("Muscle", g.rawValue), height: .ratio(0.6)).cornerRadius(3).foregroundStyle(Color.chartBlue)
                        .annotation(position: .trailing) { Text(n, format: .number.precision(.fractionLength(0))).font(.caption).foregroundStyle(.secondary) }
                }
                .chartXAxis(.hidden).frame(height: 230)
            } header: { Text("Sets per muscle, average week") } footer: { Text("Each set counts once, toward the main muscle. Around 10 or more sets a week is a common target for growth.") }
        }
        if !data.miles.isEmpty {
            Section { ChartCard(title: "Running", unit: "mi a week", digits: 1, points: data.miles, span: span, unitSize: .weekOfYear) {
                ForEach(data.miles) { BarMark(x: .value("Week", $0.date, unit: .weekOfYear), y: .value("Miles", $0.value), width: .ratio(0.7)).cornerRadius(3).foregroundStyle(Color.chartOrange) }
            } }
        }
        if !data.steps.isEmpty {
            Section { ChartCard(title: "Steps", unit: "a day", points: data.steps, span: span) {
                ForEach(data.steps) { BarMark(x: .value("Date", $0.date, unit: span.unit), y: .value("Steps", $0.value), width: .ratio(0.7)).cornerRadius(3).foregroundStyle(Color.chartBlue) }
            } }
        }
    }

    /// Most recently trained first.
    private var names: [String] {
        var seen = Set<String>()
        return entries.map(\.name).filter { seen.insert($0).inserted }
    }
}

private enum ChartRange {
    /// Runs to the edges of the first and last bar, so none are cut off.
    static func domain(_ days: Int, _ unit: Calendar.Component) -> ClosedRange<Date> {
        let cal = Calendar.current, first = cal.date(byAdding: .day, value: 1 - days, to: cal.startOfDay(for: .now))!
        return cal.dateInterval(of: unit, for: first)!.start...cal.dateInterval(of: unit, for: .now)!.end
    }
}

/// A chart with its average on top. Touch and drag to read any point.
private struct ChartCard<Marks: ChartContent>: View {
    var title: String
    var unit: String
    var digits = 0
    var points: [Point]
    var other: [Point] = []
    var names = ("", "")
    var span: Span
    /// For readings on separate days, such as weigh-ins.
    var byDay = false
    var signed = false
    var unitSize: Calendar.Component?
    var overall: Double?
    var otherOverall: Double?
    var goal: Double?
    @ChartContentBuilder var marks: () -> Marks
    @State private var picked: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(headline).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            Chart {
                marks()
                if let p = point(points) { RuleMark(x: .value("Selected", middle(p.date))).lineStyle(.init(lineWidth: 1)).foregroundStyle(Color.secondary.opacity(0.6)) }
            }
            .chartXScale(domain: ChartRange.domain(span.days, size))
            .chartYScale(domain: .automatic(includesZero: !byDay))
            .chartXSelection(value: $picked)
            .frame(height: 180)
        }
        .padding(.vertical, 4)
    }
    private var size: Calendar.Component { byDay ? .day : unitSize ?? span.unit }
    private func middle(_ d: Date) -> Date { byDay ? d : d.addingTimeInterval((size == .day ? 0.5 : 3.5) * 86_400) }
    private func point(_ list: [Point]) -> Point? {
        guard let picked else { return nil }
        return list.min { abs(middle($0.date).timeIntervalSince(picked)) < abs(middle($1.date).timeIntervalSince(picked)) }
    }
    private func text(_ v: Double) -> String {
        signed ? v.formatted(.number.precision(.fractionLength(digits)).sign(strategy: .always(includingZero: false))) : v.formatted(.number.precision(.fractionLength(digits)))
    }
    private var headline: String {
        if let p = point(points) {
            let when = (size == .day ? "" : "Week of ") + p.date.formatted(.dateTime.month().day())
            if let o = other.first(where: { $0.date == p.date }) { return "\(when): \(names.0) \(text(p.value)), \(names.1) \(text(o.value)) \(unit)" }
            return "\(when): \(text(p.value)) \(unit)"
        }
        func mean(_ l: [Point]) -> Double { l.reduce(0) { $0 + $1.value } / Double(max(1, l.count)) }
        if byDay, let last = points.last { return "7-day average \(text(last.value)) \(unit)" }
        let target = goal.map { "\nGoal (dashed line) \(text($0)) \(unit)" } ?? ""
        if !other.isEmpty { return "Average \(text(overall ?? mean(points))) \(names.0), \(text(otherOverall ?? mean(other))) \(names.1)" + target }
        return "Average \(text(overall ?? mean(points))) \(unit)" + target
    }
}

struct WeightLog: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \WeightEntry.date, order: .reverse) private var entries: [WeightEntry]
    @State private var pounds: Double?
    @State private var date = Date.now
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Weight") { HStack { TextField(entries.first.map { ProgressionAdvisor.format($0.pounds) } ?? "0", value: $pounds, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing); Text("lb").foregroundStyle(.secondary) } }
                    DatePicker("Date", selection: $date, in: ...Date.now)
                } footer: { Text("Weigh yourself in the morning, before eating, for the steadiest trend.") }
                if !entries.isEmpty {
                    Section("Past entries") {
                        ForEach(entries.prefix(60)) { e in
                            LabeledContent { Text("\(e.pounds.formatted(.number.precision(.fractionLength(1)))) lb") } label: {
                                Text(e.date, format: .dateTime.month().day().year())
                                if e.externalID != nil { Text("From Health") }
                            }
                            .deleteDisabled(e.externalID != nil)
                        }
                        .onDelete { for i in $0 { context.delete(entries[i]) } }
                    }
                }
            }
            .navigationTitle("Log weight").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { context.insert(WeightEntry(date: date, pounds: pounds!)); try? context.save(); dismiss() }.disabled(!(60...700).contains(pounds ?? 0))
                }
            }
        }
    }
}

struct ExerciseHistoryView: View {
    var name: String
    @Environment(\.modelContext) private var context
    @State private var entries: [ExerciseEntry] = []
    var body: some View {
        List {
            let points = entries.map { ExerciseSession(date: $0.date, sets: $0.completed) }.filter { $0.best1RM > 0 && !Assisted.matches(name) }
            if points.count > 1 {
                Section("Estimated one-rep max (lb)") {
                    Chart(points, id: \.date) { s in
                        LineMark(x: .value("Date", s.date), y: .value("1RM", s.best1RM))
                        PointMark(x: .value("Date", s.date), y: .value("1RM", s.best1RM)).symbolSize(18)
                    }
                    .chartYScale(domain: .automatic(includesZero: false)).frame(height: 190)
                }
            }
            if entries.isEmpty { ContentUnavailableView("No history yet", systemImage: "clock", description: Text("Sets you finish will show up here.")) }
            ForEach(entries) { e in
                Section(e.date.formatted(.dateTime.month().day().year())) {
                    ForEach(Array(e.completed.enumerated()), id: \.offset) { i, s in
                        LabeledContent("\(i + 1).  \(s.label(e.kind))") {
                            let m = OneRepMax.epley(weight: s.weight, reps: s.reps)
                            if m > 0, !Assisted.matches(name) { Text(m, format: .number.precision(.fractionLength(0))) }
                        }
                    }
                    if !e.note.isEmpty { Text(e.note).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .toolbar { GuideButton(name: name) }
        .task { entries = History.entries(name, in: context) }
    }
}
