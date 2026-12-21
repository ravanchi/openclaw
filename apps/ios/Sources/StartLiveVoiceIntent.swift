import AppIntents

struct StartLiveVoiceIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Live Voice"
    // periphery:ignore - App Intents consumes this metadata for Siri and Shortcuts.
    static let description: IntentDescription? = IntentDescription(
        "Open the current chat in OpenClaw and start a voice conversation.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        OpenClawAppModelRegistry.requestLiveVoiceStart()
        return .result()
    }
}

struct OpenClawShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartLiveVoiceIntent(),
            phrases: [
                "Start live voice with \(.applicationName)",
                "Talk to \(.applicationName)",
                "Start a conversation with \(.applicationName)",
            ],
            shortTitle: "Start Live Voice",
            systemImageName: "waveform")
        AppShortcut(
            intent: SendMessageIntent(),
            phrases: [
                "Send a message with \(.applicationName)",
                "Give \(.applicationName) a task",
                "Delegate to \(.applicationName)",
                "Tell \(.applicationName) something",
                "Give \(\.$agent) a task in \(.applicationName)",
                "Delegate to \(\.$agent) in \(.applicationName)",
            ],
            shortTitle: "Send Message",
            systemImageName: "paperplane")
        AppShortcut(
            intent: AskAgentConversationIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Ask \(.applicationName) a question",
                "Get an answer from \(.applicationName)",
                "Ask \(\.$agent) in \(.applicationName)",
                "Ask \(\.$agent) a question in \(.applicationName)",
            ],
            shortTitle: "Ask with Follow-Ups",
            systemImageName: "bubble.left.and.bubble.right")
        AppShortcut(
            intent: RunAutomationIntent(),
            phrases: ["Run an automation in \(.applicationName)"],
            shortTitle: "Run Automation",
            systemImageName: "play.circle")
    }
}
