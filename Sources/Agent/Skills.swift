import SwiftUI

/// Skills (nanocode's): instructions for a kind of task. The model sees only their names and when to use them, and
/// loads one with `skill` before such a task; it can save new ones with `save_skill`, and you can write your own.
/// The built-in ones can be changed (that makes your own copy) or turned off.
enum Skills {
    struct Skill: Identifiable, Equatable {
        var name: String
        var description: String
        var instructions: String
        var builtIn: Bool
        var id: String { name }
    }

    static let schemas = [
        ToolSchema.make("skill", "Load a skill's instructions, before a task it fits.", [("name", "string", "")], required: ["name"]),
        ToolSchema.make("save_skill", "Save how to do a kind of task as a skill for later chats (or improve one).",
                        [("name", "string", "kebab-case"), ("description", "string", "when to use it"), ("instructions", "string", "Markdown steps")],
                        required: ["name", "description", "instructions"]),
    ].joined(separator: "\n")

    static let rules = "- Before a task that fits a skill below, load it with skill.\n"

    static let builtIn: [Skill] = [
        Skill(name: "trip-planner", description: "planning a trip, a holiday or a day out", instructions: """
        1. If the dates, the number of people or the budget aren't said and they matter, ask once, briefly.
        2. Show where it is with map (the destination, and big places on the way).
        3. Plan it day by day: morning, afternoon, evening, with travel times between places, and one rainy-day idea.
        4. With web tools on, check opening times and prices of the main things; say what you couldn't check.
        5. Add a packing list. For more than two days, offer to make it a PDF with write, and to put the dates in the calendar.
        """, builtIn: true),
        Skill(name: "cv-writer", description: "writing or improving a CV, résumé or cover letter", instructions: """
        1. Ask for what's missing: the job they want, their work history, education, skills (or use what they pasted or what you remember).
        2. Keep it to one page when you can: a two-line summary, then experience (newest first, results with numbers), education, skills.
        3. Strong verbs, no "responsible for", no photos or age.
        4. For a cover letter: three short paragraphs: why this job, what they bring (two examples), a confident close.
        5. Make it a PDF with write (Markdown, clean headings), and say they can share it from the chat.
        """, builtIn: true),
        Skill(name: "daily-brief", description: "a summary of the user's day: \"what's on today\", \"brief me\", a morning summary", instructions: """
        1. calendar list for today (and tomorrow morning if it's evening).
        2. reminders list: what's due today or overdue.
        3. notes: reminders due today.
        4. If email is connected: email_list unread_only, and pick what needs an answer.
        5. Write it short: Today (times, places), To do, Email to answer, one line on anything to prepare. Skip what's empty.
        """, builtIn: true),
        Skill(name: "meal-planner", description: "planning meals for the week, recipes from what's in the fridge, a shopping list", instructions: """
        1. Ask once about diet, how many people and how much time they have to cook, unless you know it (memory).
        2. Plan the days with simple meals that share ingredients, so less goes to waste.
        3. Make the shopping list grouped by shop section, with amounts; use calculate to add up amounts.
        4. Offer to put the list in notes (a checklist) so they can tick it off in the shop.
        """, builtIn: true),
        Skill(name: "email-triage", description: "going through the inbox: what needs an answer, what's spam, tidying up", instructions: """
        1. email_list the inbox, unread_only first.
        2. Group them: needs a reply, FYI, newsletters/promotions, looks like spam or phishing.
        3. Suggest what to archive, move to junk, or answer, but don't change or send anything until the user says so.
        4. For the ones to answer, offer to write the replies (email_send, which waits for the user to send).
        """, builtIn: true),
        Skill(name: "study-coach", description: "learning a subject, revising for a test, explaining something step by step", instructions: """
        1. Ask what they already know and when the test is, if it matters.
        2. Explain in small steps with one example each; check understanding with a short question before moving on.
        3. Use calculate for any numbers, map for geography.
        4. At the end, a 5-question quiz (answers hidden at the bottom), and offer to save a summary as a note or a PDF.
        """, builtIn: true),
    ]

    private static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Skills", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static let offKey = "nc.skills.off"
    static var off: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: offKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue).sorted(), forKey: offKey) }
    }

    static func clean(_ name: String) -> String {
        String(name.lowercased().replacingOccurrences(of: #"[^a-z0-9-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(60))
    }

    /// Yours (files "name.md": a first line "description: …", then the instructions).
    static func own() -> [Skill] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "md" }.compactMap { u in
            guard let text = try? String(contentsOf: u, encoding: .utf8) else { return nil }
            var lines = text.components(separatedBy: "\n")
            var desc = ""
            if let first = lines.first, first.lowercased().hasPrefix("description:") {
                desc = String(first.dropFirst("description:".count)).trimmingCharacters(in: .whitespaces)
                lines.removeFirst()
            }
            return Skill(name: u.deletingPathExtension().lastPathComponent, description: desc,
                         instructions: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), builtIn: false)
        }
    }

    /// Every skill: yours, and the built-in ones you haven't replaced.
    static func all() -> [Skill] {
        let mine = own()
        let names = Set(mine.map(\.name))
        return (mine + builtIn.filter { !names.contains($0.name) }).sorted { $0.name < $1.name }
    }

    static var active: [Skill] { let o = off; return all().filter { !o.contains($0.name) } }

    static func save(_ s: Skill) throws {
        let name = clean(s.name)
        guard !name.isEmpty else { throw PersonalTools.Failure(message: "the name needs letters or digits") }
        let text = "description: " + s.description.replacingOccurrences(of: "\n", with: " ") + "\n\n" + s.instructions
        try Data(text.utf8).write(to: dir.appendingPathComponent(name + ".md"), options: .atomic)
    }

    /// Yours goes; a built-in one you changed comes back as it was.
    static func delete(_ name: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(clean(name) + ".md"))
    }

    /// The list for the prompt.
    static func promptText() -> String {
        guard ToolGroup.skills.on else { return "" }
        let list = active
        guard !list.isEmpty else { return "" }
        return "\nSkills (load one with skill before a task it fits):\n" + list.map { "- \($0.name): \($0.description)" }.joined(separator: "\n") + "\n"
    }

    static func run(_ name: String, _ a: [String: Any]) throws -> (String, String) {
        if name == "save_skill" {
            let s = Skill(name: a["name"] as? String ?? "", description: (a["description"] as? String ?? "").trimmingCharacters(in: .whitespaces),
                          instructions: (a["instructions"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines), builtIn: false)
            guard !s.description.isEmpty, !s.instructions.isEmpty else { throw PersonalTools.Failure(message: "a skill needs a description and instructions") }
            try save(s)
            return ("Saved", "saved the skill \(clean(s.name)): it's in the list from the next chat on")
        }
        let n = clean(a["name"] as? String ?? "")
        guard let s = active.first(where: { $0.name == n }) ?? active.first(where: { $0.name.contains(n) && !n.isEmpty }) else {
            throw PersonalTools.Failure(message: "no skill called \(n). The skills: " + active.map(\.name).joined(separator: ", "))
        }
        return (s.name, "# Skill: \(s.name)\n\(s.instructions)"
                + (AgentContext.compactNow ? "\n\n(A tool it names that you haven't loaded yet: load it with more_tools first.)" : ""))
    }
}

/// Settings → Skills: each skill with its switch; tapped, its instructions to read or change; a new one of yours.
struct SkillsWindow: View {
    @Environment(ThemeStore.self) private var theme
    @State private var skills: [Skills.Skill] = []
    @State private var off: Set<String> = Skills.off
    @State private var editing: Skills.Skill?
    @State private var isNew = false

    var body: some View {
        let p = theme.palette
        VStack(alignment: .leading, spacing: 10) {
            if let e = editing {
                SkillEditor(skill: e, isNew: isNew) { saved in
                    if let saved { try? Skills.save(saved) }
                    editing = nil
                    reload()
                } delete: {
                    Skills.delete(e.name)
                    editing = nil
                    reload()
                }
            } else {
                Text("Instructions the model follows for kinds of tasks. It sees their names and loads one when a task fits; it can save new ones too. Changing a built-in skill makes your own copy.")
                    .font(theme.font(11)).foregroundStyle(p.fg.alpha(0.5).color).fixedSize(horizontal: false, vertical: true)
                Group {
                    if skills.count <= 8 {
                        VStack(spacing: 6) { ForEach(skills) { row($0) } }
                    } else {
                        ScrollView { VStack(spacing: 6) { ForEach(skills) { row($0) } } }.frame(height: 440)
                    }
                }
                Button { isNew = true; editing = Skills.Skill(name: "", description: "", instructions: "", builtIn: false) } label: {
                    HStack(spacing: 5) { Icon("plus", size: 12, color: .white); Text("New skill") }
                }
                .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13, primary: true))
            }
        }
        .onAppear(perform: reload)
    }

    private func reload() {
        skills = Skills.all()
        off = Skills.off
        AgentContext.freeze()
    }

    private func row(_ s: Skills.Skill) -> some View {
        let p = theme.palette
        let on = !off.contains(s.name)
        return HStack(spacing: 10) {
            Button { isNew = false; editing = s } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(s.name).font(theme.ui(13, .semibold)).foregroundStyle(p.fg.color)
                        Text(s.builtIn ? "built in" : Skills.builtIn.contains { $0.name == s.name } ? "changed" : "yours")
                            .font(theme.ui(10)).foregroundStyle(p.fg.alpha(0.5).color)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(p.fg.alpha(0.07).color, in: Capsule())
                    }
                    Text(s.description).font(theme.ui(11)).foregroundStyle(p.fg.alpha(0.55).color).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                var o = Skills.off
                if on { o.insert(s.name) } else { o.remove(s.name) }
                Skills.off = o
                reload()
            } label: { MiniSwitch(on: on) }
            .buttonStyle(.plain).accessibilityLabel(on ? "Turn off \(s.name)" : "Turn on \(s.name)")
        }
        .padding(8).box(p.panel.color, border: p.border.color, radius: 8)
        .opacity(on ? 1 : 0.6)
    }
}

private struct SkillEditor: View {
    @Environment(ThemeStore.self) private var theme
    @State var skill: Skills.Skill
    let isNew: Bool
    let done: (Skills.Skill?) -> Void
    let delete: () -> Void
    @State private var confirmDelete = false

    var body: some View {
        let p = theme.palette
        let changedBuiltIn = !skill.builtIn && Skills.builtIn.contains { $0.name == skill.name }
        VStack(alignment: .leading, spacing: 8) {
            field("Name", $skill.name, "e.g. weekly-review").disabled(!isNew)
            field("When to use it", $skill.description, "one line, e.g. a review of my week")
            Text("Instructions").font(theme.ui(11.5, .medium)).foregroundStyle(p.fg.alpha(0.7).color)
            TextEditor(text: $skill.instructions)
                .font(theme.ui(13)).foregroundStyle(p.fg.color).scrollContentBackground(.hidden)
                .padding(6).frame(height: 240).box(p.panel.color, border: p.border.color, radius: 8)
            HStack(spacing: 8) {
                if !isNew && !skill.builtIn {
                    Button(changedBuiltIn ? "Restore built-in" : "Delete") { confirmDelete = true }
                        .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13, danger: true))
                }
                Spacer()
                Button("Cancel") { done(nil) }.buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13))
                Button("Save") { var s = skill; s.builtIn = false; done(s) }
                    .buttonStyle(PageButtonStyle(radius: 6, height: 30, fontSize: 13, primary: true))
                    .disabled(Skills.clean(skill.name).isEmpty || skill.description.trimmingCharacters(in: .whitespaces).isEmpty
                              || skill.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .confirmationDialog(changedBuiltIn ? "Put \(skill.name) back as it was?" : "Delete \(skill.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(changedBuiltIn ? "Restore" : "Delete", role: .destructive, action: delete)
        }
    }

    private func field(_ label: String, _ text: Binding<String>, _ hint: String) -> some View {
        let p = theme.palette
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(theme.ui(11.5, .medium)).foregroundStyle(p.fg.alpha(0.7).color)
            TextField("", text: text, prompt: Text(hint).foregroundColor(p.faint.color))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(theme.ui(13)).foregroundStyle(p.fg.color)
                .padding(.horizontal, 10).frame(height: 34).box(p.panel.color, border: p.border.color, radius: 8)
        }
    }
}
