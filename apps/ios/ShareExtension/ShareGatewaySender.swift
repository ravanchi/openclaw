import Foundation
import OpenClawKit
import OpenClawProtocol

struct ShareAttachment: Encodable, Sendable {
    let type: String
    let mimeType: String
    let fileName: String
    let content: String
}

struct ShareGatewaySender: Sendable {
    private let gateway: GatewayNodeSession
    private let config: ShareGatewayRelayConfig

    static func send(
        config: ShareGatewayRelayConfig,
        url: URL,
        message: String,
        sessionKey: String,
        attachments: [ShareAttachment] = [],
        deliver: Bool = false) async throws
    {
        try await self.withConnection(config: config, url: url) { sender in
            try await sender.send(message: message, sessionKey: sessionKey, attachments: attachments, deliver: deliver)
        }
    }

    static func withConnection<Result: Sendable>(
        config: ShareGatewayRelayConfig,
        url: URL,
        operation: @Sendable (Self) async throws -> Result) async throws -> Result
    {
        let gateway = GatewayNodeSession()
        defer {
            Task { await gateway.disconnect() }
        }
        try await gateway.connect(
            url: url,
            credentials: GatewayNodeSessionCredentials(
                token: config.token,
                password: config.password),
            connectOptions: ShareGatewayRelaySettings.connectOptions(gatewayStableID: config.gatewayStableID),
            sessionBox: ShareGatewayRelaySettings.webSocketSessionBox(
                tlsFingerprintSHA256: config.tlsFingerprintSHA256,
                requiresSystemTrust: config.basicProxyLogin != nil),
            extraHeadersProvider: { try ShareGatewayRelaySettings.currentCustomHeaders(for: config) },
            onConnected: {},
            onDisconnected: { _ in },
            onInvoke: { req in
                BridgeInvokeResponse(
                    id: req.id,
                    ok: false,
                    error: OpenClawNodeError(
                        code: .invalidRequest,
                        message: "share extension does not support node invoke"))
            })

        return try await operation(Self(gateway: gateway, config: config))
    }

    func send(
        message: String,
        sessionKey: String,
        attachments: [ShareAttachment] = [],
        deliver: Bool = false) async throws
    {
        struct AgentRequestPayload: Encodable {
            var message: String
            var sessionKey: String?
            var thinking: String
            var deliver: Bool
            var attachments: [ShareAttachment]?
            var receipt: Bool
            var receiptText: String?
            var to: String?
            var channel: String?
            var timeoutSeconds: Int?
            var key: String?
        }

        let params = AgentRequestPayload(
            message: message,
            sessionKey: sessionKey,
            thinking: "low",
            deliver: deliver,
            attachments: attachments.isEmpty ? nil : attachments,
            receipt: deliver,
            receiptText: deliver ? "Just received your iOS share + request, working on it." : nil,
            to: deliver ? self.config.deliveryTo?.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            channel: deliver ? self.config.deliveryChannel?.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            timeoutSeconds: nil,
            key: UUID().uuidString)
        let data = try JSONEncoder().encode(params)
        guard let json = String(bytes: data, encoding: .utf8)
        else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        try Task.checkCancellation()
        guard let route = await gateway.currentRoute(ifGatewayID: config.gatewayStableID),
              ShareGatewayRelaySettings.isCurrentDestinationRoute(config)
        else { throw CancellationError() }
        let result = try await gateway.request(
            method: "node.event",
            params: ["event": AnyCodable("agent.request"), "payloadJSON": AnyCodable(json)],
            timeoutMs: 25000,
            ifCurrentRoute: route)
        try ShareSendAdmissionError.requireAccepted(result)
    }
}
