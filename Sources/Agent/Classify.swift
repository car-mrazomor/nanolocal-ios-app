import Foundation

/// nanocode's classify on the phone: many items sorted into labels by the phone's own model, a batch at a time on a
/// fresh context (the chat is put back after). Every item's label goes to a CSV in the chat's scratch folder; the
/// model gets the counts and the first items.
enum Classify {
    /// A small model keeps a short list straight: fewer items a batch than nanocode's 25.
    static let batch = 10
    static let maxItems = 500

    static let schema = ToolSchema.make("classify",
        "Sort many items into labels at once (messages by topic, reviews by sentiment, rows of a CSV): the items go to the model in batches, and you get the counts and every item's label. Give items (a list of texts), or file (one item per line, or a CSV with column). multi: an item can have several labels. The full result is saved as a CSV in scratch/.",
        [("items", "array", ""), ("file", "string", "a file in your folder"), ("column", "string", "the CSV column to label (with file)"),
         ("labels", "array", ""), ("instructions", "string", "what each label means, edge cases"), ("multi", "boolean", "")],
        required: ["labels"])

    static let rules = "- classify: when the user wants many items (10 or more) sorted into labels. For a few, label them yourself.\n"

    struct Job {
        let items: [String]
        let labels: [String]
        let instructions: String
        let multi: Bool
    }

    struct Failure: Error { let message: String }

    static func job(_ a: [String: Any]) throws -> Job {
        func list(_ v: Any?) -> [String] { (v as? [Any])?.map { "\($0)" } ?? (v as? String).map { [$0] } ?? [] }
        let labels = list(a["labels"]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard labels.count >= 2 else { throw Failure(message: "give at least two labels") }
        var items = list(a["items"])
        if let f = a["file"] as? String, !f.isEmpty {
            let url = try AgentFiles.resolve(f)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw Failure(message: "\(f) isn't a text file in your folder") }
            if let column = a["column"] as? String, !column.isEmpty {
                let rows = CSV.parse(text)
                guard let head = rows.first, let col = head.firstIndex(of: column) else {
                    throw Failure(message: "no column \(column); the columns are " + (rows.first ?? []).joined(separator: ", "))
                }
                items += rows.dropFirst().map { col < $0.count ? $0[col] : "" }
            } else {
                items += text.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            }
        }
        guard !items.isEmpty else { throw Failure(message: "nothing to label: give items, or a file") }
        guard items.count <= maxItems else { throw Failure(message: "\(items.count) items; at most \(maxItems) at a time on the phone") }
        return Job(items: items, labels: labels, instructions: (a["instructions"] as? String) ?? "", multi: (a["multi"] as? Bool) ?? false)
    }

    /// One batch's prompt, for a fresh context.
    static func prompt(_ job: Job, from start: Int) -> String {
        let part = job.items[start..<min(start + batch, job.items.count)]
        let listing = part.enumerated().map { "\($0.offset + 1). " + quoted(String($0.element.prefix(600))) }.joined(separator: "\n")
        return "You label items. Answer with JSON only: a list with one entry per item, in order, each "
            + (job.multi ? "a list of the labels that apply" : "exactly one label") + ", from: " + quoted(job.labels) + "."
            + (job.instructions.isEmpty ? "" : "\n\nHow to label them:\n" + job.instructions)
            + "\n\n\(part.count) items:\n" + listing
    }

    /// The labels the model picked for a batch of `count`; nil when its answer isn't one entry per item.
    static func parse(_ answer: String, count: Int, _ job: Job) -> [[String]]? {
        func keep(_ v: Any) -> [String] {
            let picked = ((v as? [Any]) ?? [v]).map { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }
            let ok = picked.compactMap { p in job.labels.first { $0.caseInsensitiveCompare(p) == .orderedSame } }
            return job.multi ? ok : Array(ok.prefix(1)).ifEmpty(["?"])
        }
        if let open = answer.firstIndex(of: "["), let close = answer.lastIndex(of: "]"), open < close,
           let got = try? JSONSerialization.jsonObject(with: Data(answer[open...close].utf8)) as? [Any], got.count == count {
            return got.map(keep)
        }
        // or one line each ("1. positive")
        let lines = answer.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.first?.isNumber == true }
        guard lines.count == count else { return nil }
        return lines.map { line in
            let rest = line.drop { $0.isNumber || $0 == "." || $0 == ")" || $0 == " " }
            return keep(rest.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) })
        }
    }

    /// The CSV in scratch/, and what the model reads.
    static func report(_ job: Job, _ picked: [[String]], failed: Int) -> (summary: String, response: String) {
        var counts: [String: Int] = Dictionary(uniqueKeysWithValues: job.labels.map { ($0, 0) })
        for p in picked { for l in p { counts[l, default: 0] += 1 } }
        let stamp = Date().formatted(.iso8601.year().month().day().dateSeparator(.omitted).time(includingFractionalSeconds: false).timeSeparator(.omitted))
            .replacingOccurrences(of: "T", with: "-").replacingOccurrences(of: "Z", with: "")
        let name = "scratch/classified-\(stamp).csv"
        let csv = "item,label\n" + zip(job.items, picked).map { CSV.field($0) + "," + CSV.field($1.joined(separator: ";")) }.joined(separator: "\n") + "\n"
        var savedAs = name
        if let url = try? AgentFiles.resolve(name) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? csv.write(to: url, atomically: true, encoding: .utf8)) == nil { savedAs = "(couldn't save the CSV)" }
        }
        var lines = ["Labelled \(job.items.count) items; all of them in \(savedAs)", "", "Counts:"]
        lines += counts.sorted { $0.value > $1.value }.map { "- \($0.key): \($0.value)" }
        if failed > 0 { lines += ["", "\(failed) batch(es) didn't come back as a list (labelled ?)"] }
        lines += ["", "Items:"] + zip(job.items, picked).prefix(60).enumerated().map { "\($0.offset + 1). \($0.element.1.joined(separator: ", ")) · " + String($0.element.0.prefix(100)) }
        if job.items.count > 60 { lines.append("… and \(job.items.count - 60) more in the CSV") }
        let top = counts.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        return ("\(job.items.count) items: " + top, lines.joined(separator: "\n"))
    }

    private static func quoted(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed, .withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) } ?? "\(v)"
    }
}

private extension Array {
    func ifEmpty(_ other: [Element]) -> [Element] { isEmpty ? other : self }
}

/// Just enough CSV: quoted fields with commas, quotes and line breaks.
enum CSV {
    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var it = text.makeIterator()
        var pending: Character? = nil
        while let c = pending ?? it.next() {
            pending = nil
            if quoted {
                if c == "\"" {
                    if let n = it.next() { if n == "\"" { field.append("\"") } else { quoted = false; pending = n } } else { quoted = false }
                } else { field.append(c) }
            } else if c == "\"" { quoted = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\n" || c == "\r\n" || c == "\r" { row.append(field); field = ""; if row != [""] { rows.append(row) }; row = [] }
            else { field.append(c) }
        }
        row.append(field)
        if row != [""] { rows.append(row) }
        return rows
    }

    static func field(_ s: String) -> String {
        s.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
}
