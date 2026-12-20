import SwiftUI
import AppIntents
import BackgroundTasks

// MARK: - Siri and Shortcuts

/// "Ask nanolocal": opens the app and asks the question in a new chat.
struct AskIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask nanolocal"
    static let description = IntentDescription("Ask the model on your iPhone a question, in a new chat.")
    static let openAppWhenRun = true

    @Parameter(title: "Question", requestValueDialog: "What do you want to ask?")
    var question: String

    @MainActor
    func perform() async throws -> some IntentResult {
        EventLog.add("Siri/Shortcuts: ask (\(question.count) chars)")
        AgentInbox.shared.post(.ask(question))
        return .result()
    }
}

/// "Remember with nanolocal": saves a fact to the model's memory without opening the app.
struct RememberIntent: AppIntent {
    static let title: LocalizedStringResource = "Remember with nanolocal"
    static let description = IntentDescription("Tell the model something to remember about you.")

    @Parameter(title: "What to remember", requestValueDialog: "What should I remember?")
    var fact: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard ToolGroup.memory.on else {
            return .result(dialog: "Memory is turned off in nanolocal. Turn it on in Settings, Agent, Memory.")
        }
        let added = Memory.shared.add(fact)
        AgentContext.freeze()
        return .result(dialog: added ? "I'll remember that." : "I already remember that.")
    }
}

struct NanolocalShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskIntent(), phrases: ["Ask \(.applicationName)", "Ask \(.applicationName) something",
                                                  "Ask \(.applicationName) a question", "Question for \(.applicationName)",
                                                  "\(.applicationName) question", "Chat with \(.applicationName)",
                                                  "New chat in \(.applicationName)", "Talk to \(.applicationName)"],
                    shortTitle: "Ask", systemImageName: "bubble.left.and.text.bubble.right")
        AppShortcut(intent: RememberIntent(), phrases: ["Remember with \(.applicationName)", "Tell \(.applicationName) to remember",
                                                       "Remember this in \(.applicationName)", "\(.applicationName) remember"],
                    shortTitle: "Remember", systemImageName: "brain")
    }
}

// MARK: - An answer and the background

/// iOS stops an app's GPU work as soon as it's in the background, and the model runs on the GPU. So an answer being
/// written when you leave the app:
///  - on iOS 26 on a phone that lets apps use the GPU in the background, goes on there (iOS shows its progress), and
///    a notification says when it's ready;
///  - otherwise pauses, and goes on by itself when you come back.
@MainActor
final class AnswerBackground {
    static let shared = AnswerBackground()

    private var taskID: UIBackgroundTaskIdentifier = .invalid
    private var continued: AnyObject?            // the BGContinuedProcessingTask (iOS 26)
    private var progressTimer: Timer?
    /// Set while an answer runs: (how far it is 0…1, stop it).
    private var answer: (progress: () -> Double, stop: () -> Void)?

    /// iOS 26 on a phone where the GPU can be used in the background.
    var canContinue: Bool {
        if #available(iOS 26.0, *) { return BGTaskScheduler.supportedResources.contains(.gpu) }
        return false
    }

    /// Whether the answer now running goes on in the background (iOS accepted it).
    private(set) var continuing = false

    func began(progress: @escaping () -> Double, stop: @escaping () -> Void) {
        answer = (progress, stop)
        // a little time to finish what isn't GPU work (a tool step, saving the chat)
        if taskID == .invalid {
            taskID = UIApplication.shared.beginBackgroundTask(withName: "answer") { [weak self] in self?.endTask() }
        }
    }

    func ended() {
        answer = nil
        endTask()
        progressTimer?.invalidate()
        progressTimer = nil
        if #available(iOS 26.0, *), let t = continued as? BGContinuedProcessingTask {
            t.progress.completedUnitCount = t.progress.totalUnitCount
            t.setTaskCompleted(success: true)
        }
        continued = nil
        continuing = false
    }

    private func endTask() {
        if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) }
        taskID = .invalid
    }

    /// The app is about to leave the screen with an answer running: on iOS 26 with background GPU, asks to go on.
    func leaving() {
        guard answer != nil, continued == nil, canContinue else { return }
        if #available(iOS 26.0, *) {
            let id = "dev.nanocode.local.answer." + UUID().uuidString.prefix(8).lowercased()
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
                guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                MainActor.assumeIsolated {
                    guard let self, self.answer != nil else { task.setTaskCompleted(success: true); return }
                    self.continued = task
                    task.progress.totalUnitCount = 100
                    task.expirationHandler = { [weak self] in
                        DispatchQueue.main.async { self?.answer?.stop() }
                    }
                    self.progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, let a = self.answer else { return }
                            task.progress.completedUnitCount = Int64(min(99, max(1, a.progress() * 100)))
                            task.updateTitle("Writing an answer", subtitle: "nanolocal")
                        }
                    }
                }
            }
            guard ok else { return }
            let r = BGContinuedProcessingTaskRequest(identifier: id, title: "Writing an answer", subtitle: "nanolocal")
            r.strategy = .fail
            r.requiredResources = .gpu
            do {
                try BGTaskScheduler.shared.submit(r)
                continuing = true
            } catch {
                continuing = false
            }
        }
    }
}
