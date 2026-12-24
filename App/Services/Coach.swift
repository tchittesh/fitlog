import FitnessCore
import Foundation
import SwiftData

@MainActor @Observable
final class Coach {
    struct Bubble: Identifiable { let id: Int; let isUser: Bool; let text: String; let proposals: [Proposal] }
    private struct Saved: Codable { var system: String; var messages: [JSONValue]; var tools: [JSONValue]?; var proposals: [Proposal]? }

    /// The system prompt and tools are fixed when a chat starts: Claude's replies are only valid in the conversation that produced them.
    private var system = ""
    private var messages: [JSONValue] = []
    private var tools: [JSONValue] = []
    private var proposals: [Proposal] = []
    /// What the user did with the cards since Claude last heard from them.
    private var news: [String] = []
    private static let newsMark = "[App update, not typed by the user] "
    private(set) var isThinking = false
    private(set) var status = ""
    var error: String?

    private static let file = URL.documentsDirectory.appending(path: "coach.json")

    init() {
        if let data = try? Data(contentsOf: Self.file), let s = try? JSONDecoder().decode(Saved.self, from: data) {
            system = s.system; messages = s.messages; proposals = s.proposals ?? []
            // Chats from before the coach could make changes keep the tools they began with.
            tools = s.tools ?? Self.readTools
        }
    }

    var bubbles: [Bubble] {
        messages.enumerated().compactMap { i, m in
            let blocks = m["content"]?.array ?? []
            let text = blocks.filter { $0["type"]?.string == "text" }.compactMap { $0["text"]?.string }.filter { !$0.hasPrefix(Self.newsMark) }.joined(separator: "\n\n")
            let ids = blocks.filter { $0["type"]?.string == "tool_use" }.compactMap { $0["id"]?.string }
            let cards = proposals.filter { ids.contains($0.id) }
            return text.isEmpty && cards.isEmpty ? nil : Bubble(id: i, isUser: m["role"]?.string == "user", text: text, proposals: cards)
        }
    }

    func reset() { messages = []; system = ""; tools = []; proposals = []; news = []; error = nil; save() }

    /// False in a chat that began before the coach could make changes.
    var canPropose: Bool { messages.isEmpty || tools.count > Self.readTools.count }

    func act(on id: String, _ action: Proposal.Status, context: ModelContext) {
        guard !isThinking, let i = proposals.firstIndex(where: { $0.id == id }) else { return }
        do {
            switch action {
            case .applied: try proposals[i].apply(in: context)
            case .undone: try proposals[i].undo(in: context)
            default: proposals[i].status = action
            }
            error = nil
            news.append("\(proposals[i].title) (\"\(proposals[i].summary)\"): \(action.rawValue).")
            save()
        } catch { self.error = error.localizedDescription }
    }

    /// Returns false if the message did not go through, so the caller can restore the text.
    func send(_ text: String, context: ModelContext, health: HealthService) async -> Bool {
        if messages.isEmpty { system = Self.systemPrompt(); tools = Self.readTools + Self.changeTools }
        let before = messages, cards = proposals.count
        var blocks: [JSONValue] = news.isEmpty ? [] : [["type": "text", "text": .string(Self.newsMark + news.joined(separator: " "))]]
        blocks.append(["type": "text", "text": .string(text)])
        messages.append(["role": "user", "content": .array(blocks)])
        isThinking = true; error = nil; status = "Thinking"
        defer { isThinking = false; save() }
        do {
            for _ in 0..<12 {
                let reply = try await ClaudeClient.send(system: system, messages: messages, tools: tools)
                messages.append(reply.message)
                let calls = reply.toolCalls
                if calls.isEmpty {
                    if reply.text.isEmpty { throw ClaudeError.noUsableOutput }
                    news = []
                    return true
                }
                status = "Reading your log"
                messages.append(["role": "user", "content": .array(calls.map { call in
                    guard call.name.hasPrefix("propose_") else {
                        return ["type": "tool_result", "tool_use_id": .string(call.id), "content": .string(Self.run(call, context: context, health: health))]
                    }
                    do {
                        proposals.append(try Self.propose(call, context: context))
                        return ["type": "tool_result", "tool_use_id": .string(call.id), "content": "Shown to the user as a card with Apply and Not now. Nothing has changed yet."]
                    } catch {
                        let why = (error as? ChangeError)?.errorDescription ?? "The input didn't match the expected form."
                        return ["type": "tool_result", "tool_use_id": .string(call.id), "is_error": true, "content": .string(why)]
                    }
                })])
            }
            throw AppError("That took too many steps. Try a narrower question.")
        } catch {
            messages = before
            proposals.removeLast(proposals.count - cards)
            self.error = error.localizedDescription
            return false
        }
    }

    private func save() {
        try? JSONEncoder().encode(Saved(system: system, messages: messages, tools: tools, proposals: proposals)).write(to: Self.file, options: [.atomic, .completeFileProtection])
    }

    private static func systemPrompt() -> String {
        """
        You are a strength and nutrition coach inside the user's personal fitness app. Weights are in pounds. For exercises named "assisted", the weight is the machine's help, so a lower number is harder.
        Use the tools to read their log before making any claim about their training or eating, and cite the dates and numbers you relied on. If the log is thin or has gaps, say so; a day without food entries means it was not logged, not that they ate nothing.
        Be direct and practical: lead with the answer, then at most a few specific suggestions. Keep replies short enough to read on a phone, in plain sentences or short bullet lists, with no tables or headings.
        You can suggest changes with the propose_ tools. Each one shows the user a card, and nothing changes unless they tap Apply, so never say a change has been made. Propose when they ask for a change or clearly want one; otherwise describe the idea and offer. Read the current plan, goals or food first, change only what is needed, and repeat the rest of a day exactly. After proposing, say in a sentence or two why; the card already lists the details. Use propose_plan_change for lasting changes and propose_workout_change for today only. Finished workouts can't be edited.
        Calories burned are estimates; prefer the maintenance measured from their weight trend when there is one. Goals already allow for exercise, so don't tell them to eat back workout calories.
        Pain, injury, illness or signs of disordered eating call for a professional; say so plainly and don't push training or a calorie deficit through them.
        """
    }

    private static func tool(_ name: String, _ description: String, _ properties: JSONValue, _ required: JSONValue) -> JSONValue {
        ["name": .string(name), "description": .string(description),
         "input_schema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false]]
    }
    /// Leave these definitions alone: older saved chats depend on them.
    static let readTools: [JSONValue] = {
        let days: JSONValue = ["days": ["type": "integer", "description": "How many days back from today, 1 to 1500."]]
        return [
            tool("get_overview", "Today's date, daily goals, the active plan with its exercises, and how much data is logged. Call this first in a conversation.", [:], []),
            tool("get_workouts", "Strength workouts with every completed set and all notes, newest first.", days, ["days"]),
            tool("get_exercise_history", "Up to 40 sessions of one exercise with estimated one-rep max. Use the exact name from another tool.", ["name": ["type": "string"]], ["name"]),
            tool("get_activities", "Runs, volleyball and other cardio, plus daily step counts for up to 30 days.", days, ["days"]),
            tool("get_nutrition", "Calories and macros per logged day, with the foods eaten.", days, ["days"]),
        ]
    }()

    static let changeTools: [JSONValue] = {
        let summary: JSONValue = ["type": "string", "description": "One short sentence for the card, saying what changes and why."]
        let exercises: JSONValue = ["type": "array", "items": ExercisePrescription.schema(weight: false)]
        let units = " For timed work set seconds and use 0 for both rep fields; otherwise seconds is 0. Reuse exercise names from the log or plan, spelled exactly, so history carries over."
        let n: JSONValue = ["type": "number"]
        return [
            tool("get_energy_balance", "Per day: calories eaten, estimated calories burned (daily living, steps, activities, lifting) and the surplus or deficit, plus weigh-ins and, when there is enough data, maintenance measured from the weight trend.",
                 ["days": ["type": "integer", "description": "How many days back from today, 1 to 365."]], ["days"]),
            tool("propose_plan_change", "Suggest a lasting change to the active plan. For each day you change, give its complete new exercise list in order. Use an existing day name to change it, or a new name to add a day. Days you don't mention stay as they are." + units,
                 ["summary": summary,
                  "days": ["type": "array", "items": ["type": "object", "additionalProperties": false, "required": ["day", "exercises"], "properties": ["day": ["type": "string"], "exercises": exercises]]],
                  "remove_days": ["type": "array", "items": ["type": "string"]]], ["summary", "days", "remove_days"]),
            tool("propose_workout_change", "Suggest a change to the workout in progress only; the plan stays the same. Give all the work still to do, in order. sets counts only sets not yet done. Finished sets are always kept. weight_lb is null to let the app choose." + units,
                 ["summary": summary, "remaining": ["type": "array", "items": ExercisePrescription.schema(weight: true)]], ["summary", "remaining"]),
            tool("propose_goals", "Suggest new daily goals. Give all four; the macros must add up to the calories.",
                 ["summary": summary, "calories": n, "protein": n, "carbs": n, "fat": n], ["summary", "calories", "protein", "carbs", "fat"]),
            tool("propose_food_changes", "Suggest adding, correcting or removing food log entries. For update and remove, date, meal and name must match an entry from get_nutrition (ask for 14 days or fewer to see entries in full). For add and update, give the entry's full new values; for remove, repeat its current ones. To rename an entry, use new_name; otherwise null.",
                 ["summary": summary, "changes": ["type": "array", "items": [
                    "type": "object", "additionalProperties": false, "required": ["action", "date", "meal", "name", "new_name", "calories", "protein", "carbs", "fat"],
                    "properties": ["action": ["type": "string", "enum": ["add", "update", "remove"]], "date": ["type": "string", "description": "YYYY-MM-DD"],
                                   "meal": ["type": "string", "enum": .array(FoodEntry.meals.map { .string($0) })], "name": ["type": "string"], "new_name": ["anyOf": [["type": "string"], ["type": "null"]]],
                                   "calories": n, "protein": n, "carbs": n, "fat": n]]]], ["summary", "changes"]),
        ]
    }()

    static func propose(_ call: ClaudeReply.ToolCall, context: ModelContext) throws -> Proposal {
        struct PlanInput: Codable { var days: [DayChange]; var remove_days: [String]? }
        struct WorkoutInput: Codable { var remaining: [ExercisePrescription] }
        struct FoodInput: Codable {
            struct Row: Codable { var action, date, meal, name: String; var new_name: String?; var calories, protein, carbs, fat: Double }
            var changes: [Row]
        }
        func input<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(type, from: JSONEncoder().encode(call.input)) }
        try? context.save()
        let summary = call.input["summary"]?.string ?? "", change: Proposal.Change
        switch call.name {
        case "propose_plan_change":
            guard let plan = Plan.active(in: context) else { throw ChangeError("There is no active plan. The user can choose one in the Train tab.") }
            let i = try input(PlanInput.self), before = plan.draft
            change = .plan(before: before, after: try before.changing(i.days, removing: i.remove_days ?? [], resolve: ExerciseNames(context).resolve))
        case "propose_workout_change":
            guard let w = Workout.current(in: context) else { throw ChangeError("No workout is in progress.") }
            change = .workout(before: w.draft, after: try w.revised(try input(WorkoutInput.self).remaining, reason: summary, in: context))
        case "propose_goals":
            let g = try input(Macros.self)
            let weight = EnergyBook.latestWeight(context)
            try GoalCheck.check(g, resting: Energy.resting(pounds: weight, bodyFat: UserDefaults.standard.double(forKey: Pref.bodyFat)))
            guard g != Pref.goals else { throw ChangeError("Those are already the goals.") }
            change = .goals(before: Pref.goals, after: g)
        case "propose_food_changes":
            let rows = try input(FoodInput.self).changes
            guard !rows.isEmpty else { throw ChangeError("Give at least one change.") }
            var used: [FoodRecord] = []
            change = .food(try rows.map { r in
                let parts = r.date.split(separator: "-").compactMap { Int($0) }
                guard parts.count == 3, let start = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { throw ChangeError("\(r.date) is not a YYYY-MM-DD date.") }
                guard start <= .now else { throw ChangeError("\(r.date) is in the future.") }
                guard [r.calories, r.protein, r.carbs, r.fat].allSatisfy({ (0...10_000).contains($0) }) else { throw ChangeError("\(r.name): a value is out of range.") }
                let macros = Macros(calories: r.calories, protein: r.protein, carbs: r.carbs, fat: r.fat)
                if r.action == "add" {
                    let hour = ["Breakfast": 8, "Lunch": 12, "Dinner": 19][r.meal] ?? 15
                    let date = Calendar.current.isDateInToday(start) ? Date.now : Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: start)!
                    return .init(before: nil, after: FoodRecord(date: date, meal: r.meal, name: r.new_name ?? r.name, macros: macros))
                }
                let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
                let found = ((try? context.fetch(FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.date >= start && $0.date < end }))) ?? [])
                    .map { FoodRecord($0) }.filter { $0.meal == r.meal && $0.name == r.name && !used.contains($0) }
                guard let old = found.first else { throw ChangeError("No entry called \(r.name) in \(r.meal) on \(r.date).") }
                guard found.count == 1 else { throw ChangeError("\(r.name) is logged more than once in that meal. Ask the user to edit it in the Food tab.") }
                used.append(old)
                if r.action == "remove" { return .init(before: old, after: nil) }
                return .init(before: old, after: FoodRecord(date: old.date, meal: old.meal, name: r.new_name ?? old.name, macros: macros))
            })
        default: throw ChangeError("Unknown tool.")
        }
        return Proposal(id: call.id, summary: summary, change: change)
    }

    /// What Claude needs to know about the workout under way.
    static func describe(_ w: Workout) -> String {
        w.draft.entries.map { e in
            let done = e.done.map { $0.record.label(e.item.kind) }.joined(separator: ", ")
            let left = e.left.map { $0.record.label(e.item.kind) }.joined(separator: ", ")
            return "- \(e.item.name) (target \(e.item.targetText), rest \(e.item.rest)s): done: \(done.isEmpty ? "none" : done); \(e.left.count) sets left: \(left.isEmpty ? "none" : left)" + (e.note.isEmpty ? "" : " [note: \(e.note)]")
        }.joined(separator: "\n")
    }

    private static func run(_ call: ClaudeReply.ToolCall, context: ModelContext, health: HealthService) -> String {
        let days = min(max(call.input["days"]?.int ?? 30, 1), 1500)
        let since = Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: .now))!
        func day(_ d: Date) -> String { d.formatted(.iso8601.year().month().day()) }
        func sets(_ e: ExerciseEntry) -> String {
            e.completed.map { e.kind == .timed ? "\($0.seconds)s" : "\(ProgressionAdvisor.format($0.weight))x\($0.reps)" }.joined(separator: ", ")
        }
        func fetch<T: PersistentModel>(_ d: FetchDescriptor<T>) -> [T] { (try? context.fetch(d)) ?? [] }
        /// Caps output, and says so rather than cutting silently.
        func list(_ lines: [String], max: Int = 400) -> String {
            if lines.isEmpty { return "Nothing logged." }
            return lines.prefix(max).joined(separator: "\n") + (lines.count > max ? "\n(\(lines.count - max) older lines left out)" : "")
        }

        switch call.name {
        case "get_overview":
            let g = Pref.goals
            var out = ["Today: \(Date.now.formatted(date: .complete, time: .shortened))",
                       "Goals: \(Int(g.calories)) kcal, \(Int(g.protein)) g protein, \(Int(g.carbs)) g carbs, \(Int(g.fat)) g fat"]
            if let about = UserDefaults.standard.string(forKey: Pref.about), !about.isEmpty { out.append("About the user, in their words: \(about)") }
            if let w = Workout.current(in: context) { out.append("Workout in progress: \(w.name)\n" + describe(w)) }
            if let p = fetch(FetchDescriptor<Plan>(predicate: #Predicate { $0.isActive })).first {
                out.append("Active plan: \(p.name)")
                out += p.orderedDays.map { d in "- \(d.name): " + d.orderedItems.map { "\($0.name) \($0.targetText), rest \($0.rest)s" }.joined(separator: "; ") }
            }
            let ws = fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.finishedAt != nil }, sortBy: [SortDescriptor(\.startedAt)]))
            out.append(ws.isEmpty ? "No strength workouts logged." : "\(ws.count) strength workouts, \(day(ws[0].startedAt)) to \(day(ws[ws.count - 1].startedAt)).")
            return out.joined(separator: "\n")
        case "get_workouts":
            let ws = fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.finishedAt != nil && $0.startedAt >= since }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)]))
            return list(ws.flatMap { w in
                ["\(day(w.startedAt)) \(w.name)" + (w.notes.isEmpty ? "" : " [note: \(w.notes)]")] +
                    w.ordered.map { "  \($0.name): \(sets($0))" + ($0.note.isEmpty ? "" : " [note: \($0.note)]") }
            })
        case "get_exercise_history":
            return list(History.entries(call.input["name"]?.string ?? "", in: context, limit: 40).map {
                let best = ExerciseSession(date: $0.date, sets: $0.completed).best1RM
                return "\(day($0.date)): \(sets($0))" + (best > 0 ? " (est. 1RM \(Int(best)))" : "") + ($0.note.isEmpty ? "" : " [note: \($0.note)]")
            })
        case "get_activities":
            let share = UserDefaults.standard.bool(forKey: Pref.shareStrava)
            let all = fetch(FetchDescriptor<Activity>(predicate: #Predicate { $0.start >= since }, sortBy: [SortDescriptor(\.start, order: .reverse)]))
            let visible = all.filter { share || $0.source != .strava }
            var lines = visible.map { "\(day($0.start)) \($0.type): \($0.detail)" + ($0.notes.isEmpty ? "" : " [note: \($0.notes)]") }
            if visible.count < all.count { lines.insert("\(all.count - visible.count) Strava activities exist but the user has turned off sharing them (Settings > Strava).", at: 0) }
            lines += health.stepsByDay.filter { $0.key >= since }.sorted { $0.key > $1.key }.map { "\(day($0.key)) steps: \($0.value)" }
            return list(lines)
        case "get_nutrition":
            let foods = fetch(FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.date >= since }, sortBy: [SortDescriptor(\.date, order: .reverse)]))
            let byDay = Dictionary(grouping: foods) { Calendar.current.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }
            return list(byDay.map { d, foods in
                let t = foods.reduce(Macros()) { $0 + $1.macros }
                let detail = days > 14 ? "" : foods.reversed().map { "\n  [\($0.meal)] \($0.name): \(Int($0.calories)) kcal, P\(Int($0.protein)) C\(Int($0.carbs)) F\(Int($0.fat))" }.joined()
                return "\(day(d)): \(Int(t.calories)) kcal, P\(Int(t.protein)) C\(Int(t.carbs)) F\(Int(t.fat))" + (days > 14 ? " | " + foods.reversed().map(\.name).joined(separator: "; ") : detail)
            })
        case "get_energy_balance":
            let share = UserDefaults.standard.bool(forKey: Pref.shareStrava)
            let book = EnergyBook(days: min(days, 365), context: context, health: health, includeStrava: share)
            var out = [share ? "Burn is estimated." : "Burn is estimated and leaves out Strava activities, because the user has turned off sharing them."]
            if health.stepBuckets.isEmpty { out.append("No step data, so burn is probably low.") }
            if let m = book.maintenance.kcal { out.append("Maintenance measured from food and weight over the last 6 weeks: about \(Int(m)) kcal.") }
            if !book.complete.isEmpty { out.append("Average on \(book.complete.count) fully logged past days: \(Int(book.complete.map(\.balance).reduce(0, +) / Double(book.complete.count))) kcal a day (negative is a deficit).") }
            out += book.weights.suffix(60).reversed().map { "\(day($0.date)) weight: \(String(format: "%.1f", $0.pounds)) lb" }
            out += book.days.reversed().map { d in
                let food = d.date == book.today?.date ? "eaten so far \(Int(d.eaten.calories))" : d.isComplete ? "eaten \(Int(d.eaten.calories)), balance \(Int(d.balance))" : "food not fully logged"
                return "\(day(d.date)): burned \(Int(d.burned)) (living \(Int(d.daily)), steps \(Int(d.steps)), activities \(Int(d.activity)), lifting \(Int(d.lifting))), \(food)"
            }
            return list(out)
        default: return "Unknown tool."
        }
    }
}
