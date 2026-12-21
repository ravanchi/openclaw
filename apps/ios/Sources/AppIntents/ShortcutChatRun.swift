import ActivityKit
import Foundation
import OpenClawChatUI
import OpenClawKit
import OpenClawProtocol

struct ShortcutChatRun: Sendable {
    let gateway: GatewayNodeSession
    let gatewayID: String
    let route: GatewayNodeSessionRoute
    let sessionKey: String
    let runID: String

    @MainActor
    static func submit(
        gatewayID: String,
        config: ShareGatewayRelayConfig,
        url: URL,
        sessionKey: String,
        text: String,
        requiresReply: Bool) async throws -> Self?
    {
        let gateway: GatewayNodeSession?
        if requiresReply || (LiveActivityPreference.isEnabled && ActivityAuthorizationInfo().areActivitiesEnabled),
           let model = OpenClawAppModelRegistry.appModel,
           GatewayStableIdentifier.matches(model.chatTranscriptCacheGatewayID, gatewayID)
        {
            model.prepareShortcutChatConnection(gatewayID: gatewayID)
            gateway = model.operatorSession
        } else {
            gateway = nil
        }

        @Sendable func sendIfReady() async throws -> Self? {
            guard let gateway, let route = await gateway.currentRoute(ifGatewayID: gatewayID),
                  let scopes = await gateway.currentOperatorScopes(ifCurrentRoute: route),
                  scopes.contains("operator.admin") ||
                  (scopes.contains("operator.write") && (!requiresReply || scopes.contains("operator.read")))
            else { return nil }
            try Task.checkCancellation()
            guard GatewayStableIdentifier.matches(GatewaySettingsStore.activeGatewayEntry()?.stableID, gatewayID),
                  ShareGatewayRelaySettings.isCurrentDestinationRoute(config) else { throw CancellationError() }
            return try await Self.send(
                gateway: gateway, gatewayID: gatewayID, route: route, sessionKey: sessionKey, text: text)
        }

        if requiresReply {
            guard let gateway else { throw SendError.needsConnection }
            let deadline = ContinuousClock.now + .seconds(4)
            while await gateway.currentRoute(ifGatewayID: gatewayID) == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
            }
            guard let run = try await sendIfReady() else { throw SendError.needsConnection }
            return run
        }
        if let run = try await sendIfReady() { return run }
        return try await ShareGatewaySender.withConnection(config: config, url: url) { relay in
            if let run = try await sendIfReady() { return run }
            try await relay.send(message: text, sessionKey: sessionKey)
            return nil
        }
    }

    static func send(
        gateway: GatewayNodeSession,
        gatewayID: String,
        route: GatewayNodeSessionRoute,
        sessionKey: String,
        text: String) async throws -> Self
    {
        let transport = IOSGatewayChatTransport(gateway: gateway)
        let result = try await transport.sendMessage(
            sessionKey: sessionKey,
            message: text,
            thinking: "low",
            idempotencyKey: UUID().uuidString,
            attachments: [],
            ifCurrentRoute: route)
        guard ["started", "accepted", "in_flight"].contains(result.status),
              !result.runId.isEmpty else { throw ShareSendAdmissionError.unconfirmed }
        return Self(gateway: gateway, gatewayID: gatewayID, route: route, sessionKey: sessionKey, runID: result.runId)
    }

    enum Outcome: Sendable {
        case completed(OpenClawChatMessage?)
        case failed
        case unavailable
    }

    func outcome() async -> Outcome {
        let transport = IOSGatewayChatTransport(gateway: self.gateway)
        let result = await transport.waitForRunResult(
            runId: self.runID, timeoutMs: 15000, ifCurrentRoute: self.route)
        switch result?.observation {
        case .terminal(.completed):
            return await .completed(self.completedReply(transport: transport))
        case .terminal(.failed):
            return .failed
        case nil, .unavailable, .checkAgain:
            return .unavailable
        }
    }

    private func completedReply(transport: IOSGatewayChatTransport) async -> OpenClawChatMessage? {
        try? await AsyncTimeout.withTimeout(seconds: 2, onTimeout: { CancellationError() }, operation: {
            for attempt in 0...1 {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(350)) }
                let history = try await transport.historyWithReceipts(
                    sessionKey: self.sessionKey,
                    agentID: nil,
                    cursor: nil,
                    inputRunIDs: [self.runID],
                    route: self.route)
                if let reply = OpenClawChatHistoryPresentation.completedReply(
                    from: history.messages ?? [],
                    runID: self.runID,
                    inputConsumptions: history.inputConsumptions)
                {
                    return reply
                }
            }
            return nil
        })
    }

    func replyText(_ reply: OpenClawChatMessage) async throws -> String? {
        var message = reply
        if reply.isTruncated {
            guard let id = reply.transcriptMessageID, !id.isEmpty else { return nil }
            let request = OpenClawChatGatewayRequests.fullMessage(
                sessionKey: self.sessionKey, agentID: nil, messageID: id)
            guard let data = try? await self.gateway.request(
                method: request.method, params: request.params, timeoutMs: 2000, ifCurrentRoute: self.route),
                let result = try? JSONDecoder().decode(ChatMessageGetResult.self, from: data),
                result.ok, let encoded = result.message,
                let full = try? GatewayPayloadDecoding.decode(encoded, as: OpenClawChatMessage.self),
                full.transcriptMessageID == id, !full.isTruncated, full.isCompletedReply,
                full.transcriptRunID == nil || full.transcriptRunID == (reply.transcriptRunID ?? self.runID)
            else { return nil }
            message = full
        }
        try Task.checkCancellation()
        guard let active = GatewaySettingsStore.activeGatewayEntry(),
              await self.gateway.currentRoute(ifGatewayID: active.stableID) == self.route
        else { return nil }
        let text = ChatMessageVisibleText.visibleText(in: message)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
}
