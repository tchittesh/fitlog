import Foundation

public struct ImportedLog: Equatable, Sendable {
    public var date: Date
    public var exercise: String
    public var sets: [SetRecord]
    public var note = ""
}

/// JEFIT's export is one file holding several tables. This finds any table that has
/// an exercise name, a date and a log string such as "65x8,65x8", whatever the column order.
public enum JefitCSV {
    public static func parse(_ text: String, calendar: Calendar = .current) -> [ImportedLog] {
        var out: [ImportedLog] = []
        var columns: (name: Int, logs: Int, date: Int)?
        var noteColumns: (title: Int, text: Int, date: Int)?
        var notes: [String: [String]] = [:]
        func key(_ name: String, _ date: Date) -> String { "\(name)|\(calendar.startOfDay(for: date).timeIntervalSince1970)" }
        for row in rows(text) {
            let cells = row.map { $0.trimmingCharacters(in: .whitespaces) }
            let lower = cells.map { $0.lowercased() }
            if let name = index(lower, ["ename", "exercise_name", "exercise name", "exercise"]),
               let logs = index(lower, ["logs", "log", "sets"]),
               let date = index(lower, ["mydate", "date", "log_date", "timestamp"]) {
                columns = (name, logs, date)
                continue
            }
            if let title = index(lower, ["title"]), let text = index(lower, ["mynote"]), let date = index(lower, ["mydate"]) {
                noteColumns = (title, text, date)
                continue
            }
            if cells.first?.hasPrefix("#") == true { columns = nil; noteColumns = nil; continue }
            if let c = noteColumns, cells.count > max(c.title, c.text, c.date), let date = parseDate(cells[c.date], calendar), !cells[c.text].isEmpty {
                let k = key(cells[c.title], date)
                if notes[k]?.contains(cells[c.text]) != true { notes[k, default: []].append(cells[c.text]) }
                continue
            }
            guard let c = columns, cells.count > max(c.name, c.logs, c.date),
                  let date = parseDate(cells[c.date], calendar) else { continue }
            var sets = parseSets(cells[c.logs])
            // JEFIT fills in 10 lb for bodyweight moves when no weight is entered.
            if ExerciseKind.guess(cells[c.name]) == .bodyweight, sets.allSatisfy({ $0.weight == 10 }) {
                sets = sets.map { SetRecord(reps: $0.reps) }
            }
            if !sets.isEmpty, !cells[c.name].isEmpty { out.append(.init(date: date, exercise: cells[c.name], sets: sets)) }
        }
        return out.map { log in
            var log = log
            log.note = (notes[key(log.exercise, log.date)] ?? []).joined(separator: "\n")
            return log
        }
    }

    private static func index(_ cells: [String], _ names: [String]) -> Int? {
        for n in names { if let i = cells.firstIndex(of: n) { return i } }
        return nil
    }

    static func parseSets(_ s: String) -> [SetRecord] {
        s.split(separator: ",").compactMap { part in
            let p = part.lowercased().split(separator: "x").map { $0.trimmingCharacters(in: .whitespaces) }
            guard p.count == 2, let w = Double(p[0]), let r = Int(p[1]), r > 0 else { return nil }
            return SetRecord(weight: w, reps: r)
        }
    }

    static func parseDate(_ s: String, _ calendar: Calendar) -> Date? {
        if let epoch = Double(s), epoch > 1_000_000_000 { return Date(timeIntervalSince1970: epoch > 1e11 ? epoch / 1000 : epoch) }
        guard let m = s.prefixMatch(of: /(\d{4})-(\d{1,2})-(\d{1,2})/) else { return nil }
        // Noon keeps a date-only entry on the right day if the time zone changes.
        return calendar.date(from: DateComponents(year: Int(m.1), month: Int(m.2), day: Int(m.3), hour: 12))
    }

    /// RFC 4180: quoted fields may contain commas, quotes and newlines.
    static func rows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        let chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if quoted {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\n" { row.append(field); rows.append(row); row = []; field = "" }
            else { field.append(c) }
            i += 1
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}
