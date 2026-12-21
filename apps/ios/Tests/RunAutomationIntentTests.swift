import AppIntents
import Foundation
import OpenClawKit
import OpenClawProtocol
import Synchronization
import Testing
@testable import OpenClaw

@Suite(.serialized) @MainActor
struct RunAutomationIntentTests {
    @Test func runNowReportsTheGatewayOutcome() async throws {
        let gateway = AutomationGateway(
            request: { method, params in
                #expect(method == "cron.run")
                switch params["id"]?.value as? String {
                case "started": return Data(#"{"ran":true}"#.utf8)
                case "busy": return Data(#"{"ran":false,"reason":"already-running"}"#.utf8)
                default: return Data(#"{"ran":false,"reason":"invalid-spec"}"#.utf8)
                }
            },
            canManage: true,
            drafts: OperatorDrafts())
        #expect(try await gateway.runNow(id: "started") == String(localized: "Run started."))
        #expect(try await gateway.runNow(id: "busy") == String(localized: "This automation is already running."))
        await #expect(throws: AutomationFormError.notStarted) { try await gateway.runNow(id: "invalid") }
    }

    @Test func pickerAndSavedAutomationUseTheOriginalGateway() async throws {
        let action: any AppIntent.Type = RunAutomationIntent.self
        #expect(action.supportedModes == .background)
        #expect(action.authenticationPolicy == .requiresAuthentication)
        let isolation = await GatewayRegistryTestIsolation()
        defer { isolation.restore() }
        let state = try TemporaryOpenClawState()
        defer { state.restore() }
        let server = try await NativeGatewayWebSocketFixture.start(issuedDeviceTokens: [], tls: true)
        defer { server.stop() }
        let port = try #require(server.url().port)
        let gatewayID = "manual|127.0.0.1|\(port)"
        try #require(GatewaySettingsStore.upsertGatewayRegistryEntry(.init(
            stableID: gatewayID, kind: .manual, name: "Test", host: "127.0.0.1",
            port: port, useTLS: true, lastConnectedAtMs: nil), activate: true))
        let model = NodeAppModel(audioAdmissionInitiallyAllowed: false, restoringSavedGatewayRoute: true)
        let previous = OpenClawAppModelRegistry.appModel
        OpenClawAppModelRegistry.appModel = model
        defer { OpenClawAppModelRegistry.appModel = previous }
        model.connectedGatewayID = gatewayID
        model.gatewayAgents = [.init(id: "main", name: "Home"), .init(id: "ops", name: "Research")]
        let runs = Mutex<[String]>([])
        server.requestHandler = { role, method, params in
            #expect(role == "operator")
            switch method {
            case "cron.list":
                #expect(params["agentId"] == nil)
                #expect(params["compact"] as? Bool == true)
                #expect(params["includeDisabled"] as? Bool == true)
                if params["offset"] as? Int == 0 {
                    return [
                        "jobs": [["id": "first", "name": "Briefing", "agentId": "main", "enabled": false]],
                        "hasMore": true, "nextOffset": 1, "snapshotRevision": "v1",
                    ]
                }
                #expect(params["offset"] as? Int == 1)
                return [
                    "jobs": [[
                        "id": "second", "name": "task", "displayName": "Briefing",
                        "effectiveAgentId": "ops", "enabled": true,
                    ]], "hasMore": false, "snapshotRevision": "v1",
                ]
            case "cron.run":
                #expect(params["mode"] as? String == "force")
                let id = params["id"] as? String ?? ""
                runs.withLock { $0.append(id) }
                return ["enqueued": true]
            default: return nil
            }
        }
        let scopes = ["operator.admin"]
        server.acceptedOperatorScopes = scopes
        try await model.operatorSession.connect(
            url: server.url(),
            credentials: .init(token: "fixture-token", password: nil),
            connectOptions: .init(
                role: "operator", scopes: scopes, caps: [], commands: [], permissions: [:],
                clientId: "openclaw-ios", clientMode: "ui", clientDisplayName: "Shortcut",
                includeDeviceIdentity: false, allowStoredDeviceAuth: false, deviceAuthGatewayID: gatewayID),
            sessionBox: ShareGatewayRelaySettings.webSocketSessionBox(tlsFingerprintSHA256: server.fingerprint),
            onConnected: {},
            onDisconnected: { _ in },
            onInvoke: { BridgeInvokeResponse(id: $0.id, ok: false) })
        defer { Task { await model.operatorSession.disconnect() } }
        model.apply(.connected(GatewaySessionInfo(hasAdminScope: true)), to: .operator, route: nil)
        let query = ShortcutAutomation.defaultQuery
        let jobs = try await query.suggestedEntities()
        #expect(jobs.map(\.name) == ["Briefing", "Briefing"])
        #expect(jobs.map(\.enabled) == [false, true])
        let results = try await query.entities(matching: "research")
        let job = try #require(results.first)
        #expect(results.count == 1)
        #expect(job.jobID == "second")
        let saved = try await query.entities(for: [job.id])
        let intent = RunAutomationIntent()
        intent.automation = try #require(saved.first)
        let result = try await intent.perform()
        #expect(result.value == String(localized: "Run queued."))
        #expect(runs.withLock { $0 } == ["second"])
        await #expect(throws: AutomationShortcutError.unavailable) {
            try await query.entities(for: ["missing"])
        }
        model.apply(.connected(GatewaySessionInfo(hasAdminScope: false)), to: .operator, route: nil)
        await #expect(throws: AutomationShortcutError.needsAdmin) { try await intent.perform() }
        model.apply(.connected(GatewaySessionInfo(hasAdminScope: true)), to: .operator, route: nil)
        intent.automation = ShortcutAutomation(
            owner: "another-gateway", jobID: job.jobID, name: job.name,
            agentName: job.agentName, avatar: nil, enabled: true)
        await #expect(throws: AutomationShortcutError.unavailable) { try await intent.perform() }
        #expect(runs.withLock { $0 } == ["second"])
    }
}
