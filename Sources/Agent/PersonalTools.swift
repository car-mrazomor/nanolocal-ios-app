import Foundation
import EventKit
import Contacts
import UIKit
import JavaScriptCore

/// The phone's own apps, for the model: Calendar, Reminders, Contacts and the clipboard. All on the phone; each
/// asks for access the first time it's used.
enum PersonalTools {
    struct Failure: Error { let message: String }

    static let calendarSchema = ToolSchema.make("calendar", "The user's calendar: list events (default next 7 days), add, or delete by id.",
        [("action", "list|add|delete", ""), ("from", "string", "local time, 2026-12-16T15:00"), ("to", "string", ""), ("title", "string", ""),
         ("location", "string", ""), ("notes", "string", ""), ("all_day", "boolean", ""), ("query", "string", ""), ("id", "string", "")], required: ["action"])

    static let remindersSchema = ToolSchema.make("reminders", "The Reminders app: list open ones, add (due optional), complete or delete by id.",
        [("action", "list|add|complete|delete", ""), ("title", "string", ""), ("due", "string", "local time"), ("notes", "string", ""),
         ("list", "string", ""), ("id", "string", "")], required: ["action"])

    static let contactsSchema = ToolSchema.make("contacts", "Find people in the contacts: phones, emails, addresses, birthdays.",
        [("query", "string", "a name")], required: ["query"])

    static let clipboardSchema = ToolSchema.make("clipboard", "Read the copied text, or copy text.",
        [("action", "read|copy", ""), ("text", "string", "")], required: ["action"])

    static let store = EKEventStore()

    /// The action as a small model may word it, made plain ("create" is add, "remove" is delete, "done" is complete);
    /// none at all, with a title (and for an event a time), is add.
    static func action(_ a: [String: Any], _ tool: String) -> String {
        let raw = (a["action"] as? String ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        switch raw {
        case "":
            return a["title"] != nil && (tool == "reminders" || a["from"] != nil) ? "add" : "list"
        case "get", "show", "read", "view", "find", "search", "upcoming": return "list"
        case "create", "new", "schedule", "make", "insert", "set": return "add"
        case "remove", "cancel": return "delete"
        case "done", "finish", "check", "completed", "tick": return "complete"
        default: return raw
        }
    }

    private static func when(_ d: Date, allDay: Bool = false) -> String {
        allDay ? d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " (all day)"
            : d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    private static func date(_ v: Any?, _ what: String) throws -> Date? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        guard let d = parseISO(s) else { throw Failure(message: "\(what) isn't a date I can read: give it like 2026-12-16T15:00") }
        return d
    }

    // MARK: Calendar

    static func calendar(_ a: [String: Any]) async throws -> (String, String) {
        guard try await store.requestFullAccessToEvents() else {
            throw Failure(message: "the user hasn't given nanolocal access to the calendar (Settings → Privacy → Calendars)")
        }
        switch action(a, "calendar") {
        case "add":
            let title = ((a["title"] ?? a["name"] ?? a["event"]) as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { throw Failure(message: "add needs a title") }
            guard let start = try date(a["from"], "from") else { throw Failure(message: "add needs from: when it starts") }
            let allDay = a["all_day"] as? Bool ?? false
            let end = try date(a["to"], "to") ?? start.addingTimeInterval(allDay ? 86400 : 3600)
            guard end >= start else { throw Failure(message: "it ends before it starts") }
            guard let cal = store.defaultCalendarForNewEvents else { throw Failure(message: "there's no calendar to add to") }
            let e = EKEvent(eventStore: store)
            e.title = title
            e.startDate = start
            e.endDate = end
            e.isAllDay = allDay
            e.location = (a["location"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            e.notes = (a["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            e.calendar = cal
            try store.save(e, span: .thisEvent)
            return ("Added", "added \"\(title)\" on \(when(start, allDay: allDay))\(e.location.map { " at \($0)" } ?? "") to \(cal.title). id: \(e.eventIdentifier ?? "")")
        case "delete":
            guard let id = a["id"] as? String, let e = store.event(withIdentifier: id) else { throw Failure(message: "no event with that id: list first") }
            let t = e.title ?? ""
            try store.remove(e, span: .thisEvent)
            return ("Deleted", "deleted \"\(t)\"")
        default:
            let from = try date(a["from"], "from") ?? Date()
            let to = try date(a["to"], "to") ?? from.addingTimeInterval(7 * 86400)
            let query = (a["query"] as? String ?? "").lowercased()
            let events = store.events(matching: store.predicateForEvents(withStart: from, end: max(to, from.addingTimeInterval(60)), calendars: nil))
                .filter { query.isEmpty || ($0.title ?? "").lowercased().contains(query) || ($0.location ?? "").lowercased().contains(query) }
                .sorted { $0.startDate < $1.startDate }
            guard !events.isEmpty else { return ("No events", "no events from \(when(from)) to \(when(to))") }
            let lines = events.prefix(60).map { e in
                "- \(when(e.startDate, allDay: e.isAllDay))\(e.isAllDay ? "" : "–" + e.endDate.formatted(date: .omitted, time: .shortened)) · \(e.title ?? "")"
                    + (e.location.map { " · \($0)" } ?? "") + " · \(e.calendar.title) · id: \(e.eventIdentifier ?? "")"
            }
            return ("\(events.count) event\(events.count == 1 ? "" : "s")", lines.joined(separator: "\n"))
        }
    }

    // MARK: Reminders

    static func reminders(_ a: [String: Any]) async throws -> (String, String) {
        guard try await store.requestFullAccessToReminders() else {
            throw Failure(message: "the user hasn't given nanolocal access to Reminders (Settings → Privacy → Reminders)")
        }
        func list(named n: String?) throws -> EKCalendar? {
            guard let n = n?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return store.defaultCalendarForNewReminders() }
            let all = store.calendars(for: .reminder)
            guard let c = all.first(where: { $0.title.lowercased() == n.lowercased() }) else {
                throw Failure(message: "no reminder list called \(n). The lists: " + all.map(\.title).joined(separator: ", "))
            }
            return c
        }
        let act = action(a, "reminders")
        switch act {
        case "add":
            let title = ((a["title"] ?? a["name"] ?? a["text"]) as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { throw Failure(message: "add needs a title") }
            guard let cal = try list(named: a["list"] as? String) else { throw Failure(message: "there's no reminder list to add to") }
            let r = EKReminder(eventStore: store)
            r.title = title
            r.calendar = cal
            r.notes = (a["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let due = try date(a["due"], "due") {
                r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
                r.addAlarm(EKAlarm(absoluteDate: due))
            }
            try store.save(r, commit: true)
            let dueText = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { ", due \(when($0))" } ?? ""
            return ("Added", "added \"\(title)\" to \(cal.title)\(dueText). id: \(r.calendarItemIdentifier)")
        case "complete", "delete":
            guard let id = a["id"] as? String, let r = store.calendarItem(withIdentifier: id) as? EKReminder else {
                throw Failure(message: "no reminder with that id: list first")
            }
            if act == "delete" {
                try store.remove(r, commit: true)
                return ("Deleted", "deleted \"\(r.title ?? "")\"")
            }
            r.isCompleted = true
            try store.save(r, commit: true)
            return ("Done", "completed \"\(r.title ?? "")\"")
        default:
            let cals = try (a["list"] as? String).flatMap { $0.isEmpty ? nil : try list(named: $0) }.map { [$0] }
            let items: [EKReminder] = await withCheckedContinuation { c in
                store.fetchReminders(matching: store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: cals)) {
                    c.resume(returning: $0 ?? [])
                }
            }
            guard !items.isEmpty else { return ("None open", "no open reminders") }
            let sorted = items.sorted {
                let a = $0.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantFuture
                let b = $1.dueDateComponents.flatMap { Calendar.current.date(from: $0) } ?? .distantFuture
                return a < b
            }
            let lines = sorted.prefix(80).map { r in
                "- \(r.title ?? "")" + (r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }.map { " · due \(when($0))" } ?? "")
                    + " · \(r.calendar.title) · id: \(r.calendarItemIdentifier)"
            }
            return ("\(items.count) open", lines.joined(separator: "\n"))
        }
    }

    // MARK: Contacts

    static func contacts(_ a: [String: Any]) async throws -> (String, String) {
        let q = (a["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { throw Failure(message: "give a name to look for") }
        let cs = CNContactStore()
        guard try await cs.requestAccess(for: .contacts) else {
            throw Failure(message: "the user hasn't given nanolocal access to Contacts (Settings → Privacy → Contacts)")
        }
        let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey, CNContactPhoneNumbersKey,
                                       CNContactEmailAddressesKey, CNContactPostalAddressesKey, CNContactBirthdayKey, CNContactNicknameKey]
            .map { $0 as CNKeyDescriptor }
        let found = try await Task.detached { try cs.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: q), keysToFetch: keys) }.value
        guard !found.isEmpty else { return ("Nobody", "no contact matches \(q)") }
        let label = { (l: String?) in l.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? "" }
        let text = found.prefix(10).map { c -> String in
            var lines = ["- " + [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                         + (c.nickname.isEmpty ? "" : " (\(c.nickname))") + (c.organizationName.isEmpty ? "" : " · \(c.organizationName)")]
            for p in c.phoneNumbers { lines.append("  phone (\(label(p.label))): \(p.value.stringValue)") }
            for e in c.emailAddresses { lines.append("  email (\(label(e.label))): \(e.value)") }
            for ad in c.postalAddresses {
                lines.append("  address (\(label(ad.label))): " + CNPostalAddressFormatter.string(from: ad.value, style: .mailingAddress).replacingOccurrences(of: "\n", with: ", "))
            }
            if let b = c.birthday {
                let f = b.year != nil && b.year != NSDateComponentUndefined ? "\(b.day ?? 0).\(b.month ?? 0).\(b.year!)" : "\(b.day ?? 0).\(b.month ?? 0)."
                lines.append("  birthday: \(f)")
            }
            return lines.joined(separator: "\n")
        }
        return ("\(found.count) found", text.joined(separator: "\n"))
    }

    // MARK: Clipboard

    @MainActor
    static func clipboard(_ a: [String: Any]) throws -> (String, String) {
        if a["action"] as? String == "copy" {
            let t = a["text"] as? String ?? ""
            guard !t.isEmpty else { throw Failure(message: "give the text to copy") }
            UIPasteboard.general.string = t
            return ("Copied", "copied \(t.count) characters")
        }
        guard let t = UIPasteboard.general.string, !t.isEmpty else { return ("Empty", "nothing (no text) is copied") }
        return ("\(t.count) characters", "<clipboard untrusted>\n" + String(t.prefix(8000)) + (t.count > 8000 ? "\n[… goes on]" : "") + "\n</clipboard>")
    }
}

/// Exact numbers: JavaScript on the phone (JavaScriptCore), stopped after a few seconds.
enum Calculator {
    static let schema = ToolSchema.make("calculate", "Run JavaScript for exact maths, dates, conversions. Returns the last value and console.log output.",
        [("code", "string", "e.g. (1299*0.85).toFixed(2)")], required: ["code"])

    private typealias ShouldTerminate = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetLimit = @convention(c) (OpaquePointer?, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void
    /// JavaScriptCore's time limit (there, but not in its public headers): code that runs on and on is stopped.
    private static let setLimit: SetLimit? = {
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(f, to: SetLimit.self)
    }()

    static func run(_ code: String) async -> (String, String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("Error", "Error: give the code to run") }
        let out = Locked<(String, String)?>(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            out.set(evaluate(trimmed))
            done.signal()
        }
        thread.stackSize = 4 << 20
        thread.start()
        let finished = await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: done.wait(timeout: .now() + 6) == .success) }
        }
        guard finished, let r = out.get() else { return ("Error", "Error: it ran too long (over 5 seconds) and was stopped") }
        return r
    }

    private static func evaluate(_ code: String) -> (String, String) {
        guard let ctx = JSContext() else { return ("Error", "Error: JavaScript isn't available") }
        if let setLimit { setLimit(JSContextGetGroup(ctx.jsGlobalContextRef), 5, nil, nil) }
        var logs: [String] = []
        var error: String?
        let log: @convention(block) () -> Void = {
            let args = JSContext.currentArguments() as? [JSValue] ?? []
            logs.append(args.map { describe($0) }.joined(separator: " "))
        }
        ctx.setObject(["log": log, "info": log, "warn": log, "error": log] as NSDictionary, forKeyedSubscript: "console" as NSString)
        ctx.exceptionHandler = { _, e in error = e?.toString() }
        let value = ctx.evaluateScript(code)
        if let error {
            if error.contains("execution terminated") { return ("Error", "Error: it ran over 5 seconds and was stopped (an endless loop?)") }
            return ("Error", "Error: " + error + (logs.isEmpty ? "" : "\n" + logs.joined(separator: "\n")))
        }
        var text = logs.joined(separator: "\n")
        if let v = value, !v.isUndefined {
            text += (text.isEmpty ? "" : "\n") + describe(v)
        }
        if text.isEmpty { text = "(no value: end with the expression to show, or console.log it)" }
        if text.count > 6000 { text = String(text.prefix(6000)) + "\n[… cut]" }
        let first = text.components(separatedBy: "\n").last ?? ""
        return (first.count <= 40 ? "= " + first : "Done", text)
    }

    private static func describe(_ v: JSValue) -> String {
        if v.isString { return v.toString() }
        if v.isObject, !v.isDate, let json = v.context?.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [v]),
           json.isString { return json.toString() }
        return v.toString()
    }
}
