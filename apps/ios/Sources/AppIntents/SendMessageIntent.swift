import AppIntents
import Foundation
import OpenClawKit

struct SendMessageIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Send Message"
    static let description: IntentDescription? = IntentDescription(
        "Send a message to an agent’s main chat without opening OpenClaw.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(
        title: "Message",
        requestValueDialog: "What would you like to send?",
        inputConnectionBehavior: .connectToPreviousIntentResult)
    var message: String

    @Parameter(title: "Agent", description: "Leave blank to use the agent selected in OpenClaw.")
    var agent: ShortcutAgent?

    static var parameterSummary: some ParameterSummary {
        Summary("Send \(\.$message) to \(\.$agent)")
    }

    func perform() async throws -> some IntentResult {
        let (activityID, run) = try await ShortcutChatRun.start(
            message: self.message, agent: self.agent, requiresReply: false)
        await LiveActivityManager.shared.resolveShortcut(activityID, result: .success(run))
        return .result()
    }
}

struct AskAgentIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Ask Agent"
    static let description: IntentDescription? = IntentDescription(
        "Ask an agent and pass the reply to the next action as text.",
        resultValueName: "Reply")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Message", inputConnectionBehavior: .connectToPreviousIntentResult)
    var message: String

    @Parameter(title: "Agent", description: "Leave blank to use the agent selected in OpenClaw.")
    var agent: ShortcutAgent?

    static var parameterSummary: some ParameterSummary {
        Summary("Ask \(\.$agent) \(\.$message)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let (_, reply) = try await ShortcutChatRun.answer(self.message, agent: self.agent)
        return .result(value: reply)
    }
}

struct AskAgentConversationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Ask with Follow-Ups"
    static let description: IntentDescription? = IntentDescription(
        "Ask an agent a question, then ask follow-ups in the same chat. Say “Done” to finish.",
        resultValueName: "Reply")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Question", requestValueDialog: "What would you like to ask?")
    var question: String

    @Parameter(title: "Agent", description: "Leave blank to use the agent selected in OpenClaw.")
    var agent: ShortcutAgent?

    static var parameterSummary: some ParameterSummary {
        Summary("Ask \(\.$agent) \(\.$question) with follow-ups")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        try await self.ask { reply in
            try await self.$question.requestValue("\(reply)\n\nWhat else would you like to ask?")
        }
    }

    @MainActor
    func ask(requestQuestion: (String) async throws -> String) async throws
        -> some IntentResult & ReturnsValue<String> & ProvidesDialog
    {
        var (run, reply) = try await ShortcutChatRun.answer(self.question, agent: self.agent)
        while true {
            let question = try await requestQuestion(reply)
            guard !Self.endsConversation(question) else { return .result(value: reply, dialog: "Okay.") }
            (run, reply) = try await ShortcutChatRun.answer(question, agent: self.agent, continuing: run)
        }
    }

    private static func endsConversation(_ question: String) -> Bool {
        let phrase = question.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .lowercased().replacingOccurrences(of: "’", with: "'")
        return ["", "done", "i'm done", "that's all", "no thanks", "no, thanks", "cancel", "stop"].contains(phrase)
    }
}

extension ShortcutChatRun {
    fileprivate static func answer(
        _ message: String,
        agent: ShortcutAgent?,
        continuing previous: Self? = nil) async throws -> (Self, String)
    {
        try Task.checkCancellation()
        let (activityID, run) = try await Self.start(
            message: message, agent: agent, requiresReply: true, continuing: previous)
        guard let run else { throw SendError.needsConnection }
        let outcome = await LiveActivityManager.shared.awaitShortcutReply(activityID, run: run)
        try Task.checkCancellation()
        switch outcome {
        case let .completed(reply):
            guard let reply, let text = try await run.replyText(reply) else {
                throw SendError.noReply
            }
            return (run, text)
        case .failed:
            throw SendError.runFailed
        case .unavailable:
            throw SendError.replyUnavailable
        }
    }

    static func start(
        message: String,
        agent: ShortcutAgent?,
        requiresReply: Bool,
        continuing previous: Self? = nil) async throws -> (activityID: String?, run: Self?)
    {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw SendError.emptyMessage }
        guard let config = ShareGatewayRelaySettings.loadConfig(),
              let active = GatewaySettingsStore.activeGatewayEntry(),
              GatewayStableIdentifier.matches(config.gatewayStableID, active.stableID),
              !config.sessionKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: config.gatewayURLString) else { throw SendError.needsConnection }
        guard config.requiresForegroundSignIn != true else { throw SendError.needsSignIn }
        if let previous, !GatewayStableIdentifier.matches(previous.gatewayID, active.stableID) {
            throw SendError.agentUnavailable
        }

        let sessionKey: String
        if let agent {
            guard let current = await ShortcutAgentQuery.agents(ids: [agent.id], gatewayID: active.stableID).first
            else { throw SendError.agentUnavailable }
            sessionKey = current.sessionKey
        } else {
            sessionKey = previous?.sessionKey ?? config.sessionKey
        }
        if let previous, previous.sessionKey != sessionKey { throw SendError.agentUnavailable }

        let activityID = await LiveActivityManager.shared.beginShortcut(
            gatewayID: active.stableID, sessionKey: sessionKey)
        do {
            let run = try await AsyncTimeout.withTimeout(
                seconds: requiresReply ? 8 : 20,
                onTimeout: { SendError.unconfirmed },
                operation: {
                    try await ShortcutChatRun.submit(
                        gatewayID: active.stableID,
                        config: config,
                        url: url,
                        sessionKey: sessionKey,
                        text: text,
                        requiresReply: requiresReply)
                })
            return (activityID, run)
        } catch {
            let admission = error as? ShareSendAdmissionError
            await LiveActivityManager.shared.resolveShortcut(activityID, result: .failure(admission ?? .unconfirmed))
            try Task.checkCancellation()
            if let error = error as? SendError { throw error }
            if let admission { throw admission }
            throw SendError.unconfirmed
        }
    }

    enum SendError: LocalizedError {
        case emptyMessage, needsConnection, needsSignIn, agentUnavailable, unconfirmed
        case noReply, runFailed, replyUnavailable

        var errorDescription: String? {
            switch self {
            case .emptyMessage:
                String(localized: "Enter or dictate a message.")
            case .noReply:
                String(localized: "No complete text reply was available. Check the chat in OpenClaw.")
            case .runFailed:
                String(localized: "The agent couldn’t finish the request. Check the chat in OpenClaw.")
            case .replyUnavailable:
                String(localized: "Your message was sent. Check the chat in OpenClaw for the reply.")
            case .needsConnection:
                String(localized: "Open OpenClaw and connect to your Gateway first.")
            case .needsSignIn:
                String(localized: "This Gateway requires interactive sign-in. Send from OpenClaw.")
            case .agentUnavailable:
                String(localized: "Agent unavailable. Check your Gateway or choose another agent in Shortcuts.")
            case .unconfirmed:
                String(localized: "Couldn’t confirm delivery. Check the chat in OpenClaw before trying again.")
            }
        }
    }
}
