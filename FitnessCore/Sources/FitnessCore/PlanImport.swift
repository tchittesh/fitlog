import Foundation

public struct PlanDraft: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var name: String
        public var kind: ExerciseKind
        /// Goal reps per set. Ranges keep their upper end here.
        public var reps: [Int]
        public var repsLow: Int?
        public var seconds: Int
        public var rest: Int
        public init(name: String, kind: ExerciseKind, reps: [Int], repsLow: Int? = nil, seconds: Int = 0, rest: Int = 90) {
            self.name = name; self.kind = kind; self.reps = reps; self.repsLow = repsLow; self.seconds = seconds; self.rest = rest
        }
    }
    public struct Day: Codable, Equatable, Sendable {
        public var name: String
        /// 1 = Sunday ... 7 = Saturday, matching Calendar. Nil when the plan is not tied to weekdays.
        public var weekday: Int?
        public var items: [Item]
        public init(name: String, weekday: Int? = nil, items: [Item]) { self.name = name; self.weekday = weekday; self.items = items }
    }
    public var name: String
    public var source: String
    public var days: [Day]
    public init(name: String, source: String, days: [Day]) { self.name = name; self.source = source; self.days = days }
}

public enum PageText {
    /// Visible text of a page, one entry per element.
    public static func lines(_ html: String) -> [String] {
        var s = html
        for pattern in ["(?s)<!--.*?-->", "(?si)<(script|style|noscript|svg)\\b.*?</\\1>"] {
            s = s.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "<[^>]+>", with: "\n", options: .regularExpression)
        return decodeEntities(s).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func decodeEntities(_ s: String) -> String {
        var s = s
        for (k, v) in ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#x27;": "'", "&#39;": "'", "&apos;": "'",
                       "&ndash;": "–", "&mdash;": "—", "&#8211;": "–", "&times;": "×"] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s.replacingOccurrences(of: "&amp;", with: "&")
    }

    static func heading(_ html: String) -> String? {
        guard let r = html.range(of: "(?s)<h1[^>]*>.*?</h1>", options: .regularExpression) else { return nil }
        return lines(String(html[r])).joined(separator: " ")
    }
}

/// Reads jefit.com/routines/... and jefit.com/programs/... without needing AI.
public enum JefitPage {
    static let weekdays = ["Sun": 1, "Mon": 2, "Tue": 3, "Wed": 4, "Thu": 5, "Fri": 6, "Sat": 7]

    public static func canParse(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), host == "jefit.com" || host.hasSuffix(".jefit.com") else { return false }
        return url.path().hasPrefix("/routines/") || url.path().hasPrefix("/programs/")
    }

    public static func parse(html: String, source: String) -> PlanDraft? {
        let lines = PageText.lines(html)
        let name = PageText.heading(html) ?? "Imported plan"
        let days: [PlanDraft.Day]
        if let i = lines.firstIndex(of: "Edit Routine") {
            days = routine(Array(lines[(i + 1)...]))
        } else if let i = lines.firstIndex(of: "Day-by-Day Exercise Schedule") {
            days = program(Array(lines[(i + 1)...]))
        } else {
            return nil
        }
        let training = days.filter { !$0.items.isEmpty }
        return training.isEmpty ? nil : PlanDraft(name: name, source: source, days: training)
    }

    private static func routine(_ lines: [String]) -> [PlanDraft.Day] {
        var days: [PlanDraft.Day] = []
        var i = 0
        while i < lines.count, lines[i] != "Footer" {
            if weekdays[lines[i]] != nil || lines[i] == "Any" || lines[i].wholeMatch(of: /Day \d+/) != nil,
               i + 2 < lines.count, lines[i + 2].hasPrefix("Est.") {
                days.append(.init(name: lines[i + 1], weekday: weekdays[lines[i]], items: []))
                i += 3
                continue
            }
            if !days.isEmpty, i + 1 < lines.count, let m = lines[i + 1].wholeMatch(of: /(\d+) Sets?(?: x ([\d,\s]+) Reps?)?/) {
                let sets = min(Int(m.1) ?? 3, 20)
                let listed = (m.2.map(String.init) ?? "").split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                let kind: ExerciseKind = listed.isEmpty ? .timed : .guess(lines[i])
                days[days.count - 1].items.append(.init(name: lines[i], kind: kind, reps: expand(listed, to: sets), seconds: kind == .timed ? 30 : 0))
                i += 2
                continue
            }
            i += 1
        }
        return days
    }

    private static func program(_ lines: [String]) -> [PlanDraft.Day] {
        var days: [PlanDraft.Day] = []
        var i = 0
        while i < lines.count {
            if let m = lines[i].wholeMatch(of: /Day (\d+): (.+)/) {
                days.append(.init(name: String(m.2), items: []))
            } else if !days.isEmpty, i + 3 < lines.count,
                      let sets = Int(lines[i + 1]), (1...20).contains(sets),
                      let rest = lines[i + 3].wholeMatch(of: /(\d+)\s*s/).flatMap({ Int($0.1) }),
                      let r = RepRange(lines[i + 2]) {
                let kind: ExerciseKind = r.isSeconds ? .timed : .guess(lines[i])
                days[days.count - 1].items.append(.init(
                    name: lines[i], kind: kind, reps: Array(repeating: r.isSeconds ? 1 : r.high, count: sets),
                    repsLow: r.isSeconds || r.low == r.high ? nil : r.low, seconds: r.isSeconds ? r.high : 0, rest: rest))
                i += 4
                continue
            }
            i += 1
        }
        return days
    }

    static func expand(_ reps: [Int], to sets: Int) -> [Int] {
        guard let last = reps.last else { return Array(repeating: 1, count: sets) }
        return (0..<sets).map { $0 < reps.count ? reps[$0] : last }
    }
}

/// "8-12", "5", "10/leg", "30-45s", "30 sec".
struct RepRange {
    var low: Int, high: Int, isSeconds: Bool
    init?(_ text: String) {
        let t = text.lowercased().replacingOccurrences(of: "–", with: "-")
        guard let m = t.prefixMatch(of: /(\d+)(?:\s*-\s*(\d+))?\s*(s\b|sec|seconds)?/), let a = Int(m.1) else { return nil }
        low = a; high = m.2.flatMap { Int($0) } ?? a; isSeconds = m.3 != nil
    }
}
