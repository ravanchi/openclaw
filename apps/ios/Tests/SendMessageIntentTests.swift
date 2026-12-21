import ActivityKit
import AppIntents
import Foundation
import OpenClawChatUI
import OpenClawKit
import OpenClawProtocol
import Synchronization
import Testing
import UIKit
@testable import OpenClaw

@Suite(.serialized) @MainActor
struct SendMessageIntentTests {
    @Test func `send is a background action requiring authentication`() {
        let action: any AppIntent.Type = SendMessageIntent.self
        #expect(action is any LiveActivityIntent.Type)
        #expect(action.description != nil)
        #expect(action.supportedModes == .background)
        #expect(action.authenticationPolicy == .requiresAuthentication)
        for intent: any AppIntent.Type in [AskAgentIntent.self, AskAgentConversationIntent.self] {
            #expect(intent is any LiveActivityIntent.Type)
            #expect(intent.supportedModes == .background)
            #expect(intent.authenticationPolicy == .requiresAuthentication)
        }
    }

    @Test(arguments: [
        "accepted",
        "rejected",
        "legacy",
        "wrong-gateway",
        "sign-in",
        "empty",
        "switched",
        "pinned",
        "ask",
        "ask-pinned",
        "ask-follow-up",
        "ask-follow-up-pinned",
        "ask-follow-up-switched",
        "ask-follow-up-cancel",
        "ask-truncated",
        "ask-missing",
        "ask-error",
        "ask-timeout",
        "ask-no-read",
        "ok",
        "late-reply",
        "missing-reply",
        "error",
        "timeout"
    ])
    func `shortcut sends to the intended main chat and requires admission`(_ scenario: String) async throws {
        let isolation = await GatewayRegistryTestIsolation()
        defer { isolation.restore() }
        let state = try TemporaryOpenClawState()
        defer { state.restore() }
        let server = try await NativeGatewayWebSocketFixture.start(issuedDeviceTokens: [], tls: true)
        defer { server.stop() }
        let url = server.url()
        let port = try #require(url.port)
        let gatewayID = "manual|127.0.0.1|\(port)"
        GatewaySettingsStore.saveGatewaySelectedAgentId(stableID: gatewayID, agentId: "research")
        defer { GatewaySettingsStore.saveGatewaySelectedAgentId(stableID: gatewayID, agentId: nil) }
        try #require(GatewaySettingsStore.upsertGatewayRegistryEntry(.init(
            stableID: gatewayID, kind: .manual, name: "Test", host: "127.0.0.1",
            port: port, useTLS: true, lastConnectedAtMs: nil), activate: true))
        let agentID = scenario == "ok" ? "bot-c7000000-0000-4000-8000-000000000000" : "research"
        try #require(ShareGatewayRelaySettings.saveConfig(.init(
            gatewayURLString: url.absoluteString,
            gatewayStableID: scenario == "wrong-gateway" ? "another" : gatewayID,
            token: "fixture-token", password: nil, sessionKey: "agent:\(agentID):main",
            deliveryChannel: "telegram", deliveryTo: "fixture",
            requiresForegroundSignIn: scenario == "sign-in", tlsFingerprintSHA256: server.fingerprint)))

        if scenario == "accepted" {
            let model = NodeAppModel(audioAdmissionInitiallyAllowed: false)
            await model.refreshAgentAvatars(model.agentAvatarRequest)
            #expect(ShareGatewayRelaySettings.loadConfig()?.sessionKey == "agent:research:main")
        }
        let expectedSession = scenario == "pinned" ? "agent:writing:inbox" : "agent:research:main"
        server.requestHandler = { role, method, params in
            guard role == "node", method == "node.event",
                  params["event"] as? String == "agent.request",
                  let json = params["payloadJSON"] as? String,
                  let body = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  body["message"] as? String == "Plan the launch",
                  body["sessionKey"] as? String == expectedSession,
                  body["deliver"] as? Bool == false, body["receipt"] as? Bool == false,
                  body["channel"] == nil, body["to"] == nil
            else {
                Issue.record("Unexpected Gateway request")
                return nil
            }
            if scenario == "legacy" { return ["ok": true] }
            if scenario == "accepted" || scenario == "pinned" {
                return ["ok": true, "event": "agent.request", "handled": true, "reason": "accepted"]
            }
            return ["ok": true, "event": "agent.request", "handled": false]
        }
        let intent = SendMessageIntent()
        intent.message = scenario == "empty" ? "  " : " Plan the launch\n"
        switch scenario {
        case "ask", "ask-pinned", "ask-truncated", "ask-missing", "ask-error", "ask-timeout", "ask-no-read",
             "ask-follow-up", "ask-follow-up-pinned", "ask-follow-up-switched", "ask-follow-up-cancel":
            try await self.verifyAsk(server: server, gatewayID: gatewayID, scenario: scenario)
        case "ok", "late-reply", "missing-reply", "error", "timeout":
            try await self.verifyLiveRun(
                intent,
                server: server,
                gatewayID: gatewayID,
                agentID: agentID,
                status: scenario)
        case "pinned":
            try await self.verifyPinnedAgent(intent, server: server)
        case "switched":
            let original = try #require(ShareGatewayRelaySettings.loadConfig())
            let model = NodeAppModel(audioAdmissionInitiallyAllowed: false, restoringSavedGatewayRoute: true)
            model.setSelectedAgentId("writing")
            #expect(ShareGatewayRelaySettings.loadConfig()?.sessionKey == "agent:writing:main")
            await #expect(throws: CancellationError.self) {
                try await ShareGatewaySender.send(
                    config: original, url: url, message: "Plan the launch", sessionKey: original.sessionKey)
            }
        case "accepted":
            let result = try await intent.perform()
            #expect(!(result is any ProvidesDialog))
            #expect(result.value == nil)
            #expect(server.roles == ["node"])
        case "rejected", "legacy":
            let model = NodeAppModel(audioAdmissionInitiallyAllowed: false, restoringSavedGatewayRoute: true)
            let previous = OpenClawAppModelRegistry.appModel
            let previousEnabled = UserDefaults.standard.object(forKey: LiveActivityPreference.key)
            OpenClawAppModelRegistry.appModel = model
            UserDefaults.standard.set(true, forKey: LiveActivityPreference.key)
            defer {
                LiveActivityManager.shared.endActivity(reason: "test")
                UserDefaults.standard.set(previousEnabled, forKey: LiveActivityPreference.key)
                OpenClawAppModelRegistry.appModel = previous
            }
            let expected: ShareSendAdmissionError = scenario == "legacy" ? .unconfirmed : .rejected(nil)
            await #expect(throws: expected) { try await intent.perform() }
            let activity = try #require(Activity<OpenClawActivityAttributes>.activities.first {
                $0.attributes.sessionKey == expectedSession && $0.activityState == .active
            })
            try await self.awaitPhase(scenario == "legacy" ? .offline : .failed, on: activity)
        default:
            let expected: ShortcutChatRun.SendError = switch scenario {
            case "empty": .emptyMessage
            case "sign-in": .needsSignIn
            default: .needsConnection
            }
            await #expect(throws: expected) { try await intent.perform() }
            #expect(server.requests.isEmpty)
        }
    }

    private func awaitPhase(
        _ phase: OpenClawActivityAttributes.ContentState.Phase,
        on activity: Activity<OpenClawActivityAttributes>) async throws
    {
        let deadline = ContinuousClock.now + .seconds(3)
        while activity.activityState == .active, activity.content.state.phase != phase, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(activity.activityState == .active)
        try #require(activity.content.state.phase == phase)
    }

    private func verifyLiveRun(
        _ intent: SendMessageIntent,
        server: NativeGatewayWebSocketFixture,
        gatewayID: String,
        agentID: String,
        status: String) async throws
    {
        let defaults = UserDefaults.standard
        let previousEnabled = defaults.object(forKey: LiveActivityPreference.key)
        let previous = OpenClawAppModelRegistry.appModel
        let model = NodeAppModel(audioAdmissionInitiallyAllowed: false, restoringSavedGatewayRoute: true)
        let key = "agent:\(agentID):main"
        let identity = status == "timeout" ? nil : ["emoji": OpenClawProtocol.AnyCodable("🦊")]
        model.gatewayAgents = [.init(id: agentID, name: "Ms.Claw", identity: identity)]
        if status == "error" {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).pngData { context in
                UIColor.orange.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            }
            let store = try #require(await model.prepareChatOfflineStore())
            await store.storeAgentIdentities([
                .init(
                    agentID: agentID,
                    rosterName: "Ms.Claw",
                    identityName: nil,
                    emoji: "🦊",
                    isDefault: false,
                    avatar: image),
            ])
        }
        model.agentIdentitiesOwnerID = model.chatViewModelOwnerID
        model.agentIdentities[agentID] = IOSResolvedAgentIdentity(
            entry: .init(agentID: agentID, source: nil, rosterName: "Ms.Claw"),
            name: agentID,
            avatarSource: nil)
        OpenClawAppModelRegistry.appModel = model
        defaults.set(true, forKey: LiveActivityPreference.key)
        defer {
            LiveActivityManager.shared.endActivity(reason: "test")
            defaults.set(previousEnabled, forKey: LiveActivityPreference.key)
            OpenClawAppModelRegistry.appModel = previous
        }
        let scopes = ["operator.read", "operator.write"]
        let submission = AsyncStream<Void>.makeStream()
        let admit = DispatchSemaphore(value: 0)
        defer { admit.signal() }
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let historyReads = Mutex(0)
        let completed = ["ok", "late-reply", "missing-reply"].contains(status)
        server.requestHandler = { role, method, params in
            guard role == "operator" else {
                Issue.record("Unexpected fallback delivery")
                return nil
            }
            if method == "chat.send" {
                #expect(params["sessionKey"] as? String == key)
                #expect(params["deliver"] as? Bool != true)
                submission.continuation.yield()
                _ = admit.wait(timeout: .now() + 4)
                return ["status": "started", "runId": "shortcut-run"]
            }
            if method == "agent.wait" {
                #expect(params["runId"] as? String == "shortcut-run")
                _ = release.wait(timeout: .now() + 4)
                return ["status": completed ? "ok" : status, "runId": "shortcut-run"]
            }
            if method == "chat.history" {
                #expect(params["sessionKey"] as? String == key)
                #expect(params["inputRunIds"] as? [String] == ["shortcut-run"])
                let read = historyReads.withLock { count in
                    count += 1
                    return count
                }
                if status == "late-reply", read == 2 {
                    return [
                        "sessionKey": key,
                        "inputConsumptions": [["runId": "shortcut-run", "consumedByEventId": "input"]],
                        "messages": [
                            ["role": "user", "content": "Plan the launch", "__openclaw": ["id": "input"]],
                            ["role": "assistant", "content": "Launch is scheduled.", "stopReason": "stop"],
                        ],
                    ]
                }
                let messages: [[String: Any]] = [
                    ["role": "assistant", "content": "Old answer", "__openclaw": ["runId": "old"]],
                    [
                        "role": "assistant", "content": "**Launch** is [scheduled](https://example.org).",
                        "stopReason": "stop", "__openclaw": ["runId": status == "ok" ? "shortcut-run" : "other"],
                    ],
                    ["role": "assistant", "content": "Unrelated answer", "__openclaw": ["runId": "new"]],
                ]
                return ["sessionKey": key, "messages": messages]
            }
            return nil
        }
        try await self.connect(model, server: server, gatewayID: gatewayID, scopes: scopes)
        defer { Task { await model.operatorSession.disconnect() } }
        let send = Task {
            defer { submission.continuation.finish() }
            _ = try await intent.perform()
        }
        for await _ in submission.stream {
            break
        }
        let pending = Activity<OpenClawActivityAttributes>.activities.first {
            $0.attributes.sessionKey == key && $0.activityState == .active
        }
        #expect(pending?.content.state.phase == .sending)
        if let pending {
            let sending = OpenClawActivityPresentation(state: pending.content.state)
            #expect(sending.compactMark == .sending)
            #expect(sending.lockLines.first?.text == "Sending message…")
        }
        admit.signal()
        try await send.value
        let activity = try #require(Activity<OpenClawActivityAttributes>.activities.first {
            $0.attributes.sessionKey == key && $0.activityState == .active
        })
        #expect(activity.id == pending?.id)
        try await self.awaitPhase(.accepted, on: activity)
        let sent = OpenClawActivityPresentation(state: activity.content.state)
        #expect(sent.lockLines.first?.text == "Message sent")
        #expect(activity.attributes.agentName == "Ms.Claw")
        if status == "error" {
            let portrait = OpenClawActivityAvatarStore.image(named: activity.content.state.avatarFile)
            #expect(portrait != nil)
            await model.makeChatOfflineStore()?.storeAgentIdentities([])
        } else {
            #expect(activity.content.state.avatarFile == nil)
            #expect(activity.content.state.badge == (identity == nil ? "M" : "🦊"))
        }
        #expect(activity.content.state.caption == "Ms.Claw")
        try await self.awaitPhase(.working, on: activity)
        let working = OpenClawActivityPresentation(state: activity.content.state)
        #expect(working.compactMark == .dots)
        #expect(working.islandLines.first?.text == "Working…")
        #expect(activity.content.staleDate != nil)
        if status == "timeout" { LiveActivityManager.shared.endActivity(reason: "background_idle") }
        release.signal()
        let phase: OpenClawActivityAttributes.ContentState.Phase = switch status {
        case "ok", "late-reply", "missing-reply": .finished
        case "error": .failed
        default: .offline
        }
        try await self.awaitPhase(phase, on: activity)
        let final = OpenClawActivityPresentation(state: activity.content.state)
        if status == "error" { #expect(final.lockLines.first?.text == "Message failed") }
        let reads = historyReads.withLock { $0 }
        if completed {
            #expect(final.reply == (status == "missing-reply" ? "Reply ready" : "Launch is scheduled."))
            #expect(reads == (status == "ok" ? 1 : 2))
        } else {
            #expect(reads == 0)
        }
        #expect(server.roles == ["operator"])
        if status == "ok" {
            let link = try #require(OpenClawActivityLink.url(for: activity.attributes))
            model.openLiveActivityChat(link)
            #expect(model.selectedAgentId == agentID)
            #expect(model.chatSessionKey == key)
            let end = Date.now.addingTimeInterval(12)
            while activity.activityState == .active, Date.now < end {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(activity.activityState == .ended)
            #expect(activity.content.state.phase == .finished)
            #expect(activity.content.state.reply == "Launch is scheduled.")
        }
    }

    private func connect(
        _ model: NodeAppModel,
        server: NativeGatewayWebSocketFixture,
        gatewayID: String,
        scopes: [String]) async throws
    {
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
    }

    private func verifyAsk(server: NativeGatewayWebSocketFixture, gatewayID: String, scenario: String) async throws {
        let previous = OpenClawAppModelRegistry.appModel
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: LiveActivityPreference.key)
        let model = NodeAppModel(audioAdmissionInitiallyAllowed: false, restoringSavedGatewayRoute: true)
        OpenClawAppModelRegistry.appModel = model
        let pinned = scenario == "ask-pinned" || scenario == "ask-follow-up-pinned"
        defaults.set(pinned, forKey: LiveActivityPreference.key)
        defer {
            LiveActivityManager.shared.endActivity(reason: "test")
            defaults.set(enabled, forKey: LiveActivityPreference.key)
            OpenClawAppModelRegistry.appModel = previous
            Task { await model.operatorSession.disconnect() }
        }
        var agent: ShortcutAgent?
        if pinned {
            let store = try #require(await model.prepareChatOfflineStore())
            let routing = try #require(OpenClawChatSessionRoutingIdentity(
                scope: "per-sender", mainSessionKey: "inbox", defaultAgentID: "research"))
            await store.storeSessionRoutingIdentity(routing)
            await store.storeAgentIdentities([
                .init(
                    agentID: "writing",
                    rosterName: "Editor",
                    identityName: "Ms.Claw",
                    emoji: nil,
                    isDefault: false,
                    avatar: nil),
            ])
            let query = ShortcutAgent.defaultQuery
            let agents = try await query.suggestedEntities()
            let editor = try #require(agents.first { $0.agentID == "writing" })
            #expect(editor.name == "Ms.Claw")
            #expect(editor.displayRepresentation.synonyms.map { String(localized: $0) } == ["Ms Claw"])
            for spoken in ["Ms. Claw", "ms claw"] {
                let matches = try await query.entities(matching: spoken)
                #expect(matches.map(\.id) == [editor.id])
            }
            agent = try await query.entities(for: [editor.id]).first
        }
        let key = pinned ? "agent:writing:inbox" : "agent:research:main"
        let answer = String(repeating: "First draft. ", count: 20) + "Ready to send."
        let sends = Mutex(0)
        server.requestHandler = { role, method, params in
            #expect(role == "operator")
            switch method {
            case "chat.send":
                sends.withLock { $0 += 1 }
                #expect(params["message"] as? String == "Plan the launch")
                #expect(params["sessionKey"] as? String == key)
                return ["status": "started", "runId": "ask-run"]
            case "agent.wait":
                #expect(params["runId"] as? String == "ask-run")
                let status = switch scenario {
                case "ask-timeout": "timeout"
                case "ask-error": "error"
                default: "ok"
                }
                return ["status": status, "runId": "ask-run"]
            case "chat.history":
                #expect(params["sessionKey"] as? String == key)
                let truncated = scenario == "ask-truncated"
                let messages: [[String: Any]] = [
                    [
                        "role": "assistant", "content": truncated ? "First draft…" : answer, "stopReason": "stop",
                        "__openclaw": [
                            "runId": scenario == "ask-missing" ? "old" : "ask-run", "id": "answer",
                            "truncated": truncated,
                        ],
                    ],
                    ["role": "assistant", "content": "Other answer", "__openclaw": ["runId": "other"]],
                ]
                return ["sessionKey": key, "messages": messages]
            case "chat.message.get":
                #expect(scenario == "ask-truncated")
                #expect(params["messageId"] as? String == "answer")
                return ["ok": true, "message": [
                    "role": "assistant", "content": answer, "__openclaw": ["id": "answer", "runId": "ask-run"],
                ]]
            default:
                Issue.record("Unexpected request")
                return nil
            }
        }
        let scopes = scenario == "ask-no-read" ? ["operator.write"] : ["operator.read", "operator.write"]
        try await self.connect(model, server: server, gatewayID: gatewayID, scopes: scopes)
        if scenario.hasPrefix("ask-follow-up") {
            let conversation = AskAgentConversationIntent()
            conversation.agent = agent
            conversation.question = "Plan the launch"
            try await self.verifyConversation(
                conversation, scenario: scenario, model: model, server: server, key: key, firstReply: answer)
            #expect(sends.withLock { $0 } == 1)
            #expect(server.roles == ["operator"])
            return
        }
        let ask = AskAgentIntent()
        ask.agent = agent
        ask.message = " Plan the launch "
        let expectedError: ShortcutChatRun.SendError? = switch scenario {
        case "ask-no-read": .needsConnection
        case "ask-timeout": .replyUnavailable
        case "ask-error": .runFailed
        case "ask-missing": .noReply
        default: nil
        }
        if let expectedError {
            await #expect(throws: expectedError) { try await ask.perform() }
        } else {
            let result: any ReturnsValue<String> = try await ask.perform()
            let value: String = try #require(result.value)
            #expect(value == answer)
            #expect(!(result is any ProvidesDialog))
            if scenario == "ask" {
                self.expectFollowUp(server, key: key, message: answer)
                let next = AskAgentIntent()
                next.message = value
                let second = try await next.perform()
                #expect(second.value == "Approved")
            }
        }
        #expect(sends.withLock { $0 } == (scenario == "ask-no-read" ? 0 : 1))
        #expect(server.roles == ["operator"])
    }

    private func verifyConversation(
        _ intent: AskAgentConversationIntent,
        scenario: String,
        model: NodeAppModel,
        server: NativeGatewayWebSocketFixture,
        key: String,
        firstReply: String) async throws
    {
        var prompts: [String] = []
        do {
            let result: any ReturnsValue<String> = try await intent.ask { reply in
                prompts.append(reply)
                try #require(prompts.count <= 2)
                if prompts.count == 2 { return scenario == "ask-follow-up-pinned" ? "That’s all!" : " Done. " }
                if scenario == "ask-follow-up-cancel" { throw CancellationError() }

                let question = "Stop after the first draft or keep going?"
                self.expectFollowUp(server, key: key, message: question, changedAgent: scenario == "ask-follow-up")
                if scenario == "ask-follow-up-switched" {
                    let other = "manual|127.0.0.1|12345"
                    try #require(GatewaySettingsStore.upsertGatewayRegistryEntry(.init(
                        stableID: other, kind: .manual, name: "Other", host: "127.0.0.1",
                        port: 12345, useTLS: true, lastConnectedAtMs: nil), activate: true))
                    try #require(ShareGatewayRelaySettings.saveConfig(.init(
                        gatewayURLString: "wss://127.0.0.1:12345", gatewayStableID: other, token: "fixture-token",
                        password: nil, sessionKey: key)))
                } else if scenario == "ask-follow-up" {
                    model.setSelectedAgentId("writing")
                    #expect(ShareGatewayRelaySettings.loadConfig()?.sessionKey == "agent:writing:main")
                }
                return question
            }
            #expect(scenario == "ask-follow-up" || scenario == "ask-follow-up-pinned")
            #expect(result is any ProvidesDialog)
            #expect(result.value == "Approved")
            #expect(prompts == [firstReply, "Approved"])
        } catch is CancellationError where scenario == "ask-follow-up-cancel" {
            #expect(prompts == [firstReply])
        } catch ShortcutChatRun.SendError.agentUnavailable where scenario == "ask-follow-up-switched" {
            #expect(prompts == [firstReply])
        }
    }

    private func expectFollowUp(
        _ server: NativeGatewayWebSocketFixture, key: String, message: String, changedAgent: Bool = false)
    {
        server.requestHandler = { _, method, params in
            switch method {
            case "sessions.list" where changedAgent:
                #expect(params["agentId"] as? String == "writing")
                return ["sessions": []]
            case "chat.send":
                #expect(params["message"] as? String == message)
                #expect(params["sessionKey"] as? String == key)
                return ["status": "started", "runId": "follow-up"]
            case "agent.wait":
                return ["status": "ok", "runId": "follow-up"]
            case "chat.history":
                #expect(params["sessionKey"] as? String == key)
                return ["sessionKey": key, "messages": [
                    ["role": "assistant", "content": "Approved", "__openclaw": ["runId": "follow-up"]],
                ]]
            default:
                Issue.record("Unexpected follow-up request: \(method)")
                return nil
            }
        }
    }

    private func verifyPinnedAgent(_ intent: SendMessageIntent, server: NativeGatewayWebSocketFixture) async throws {
        let model = NodeAppModel(audioAdmissionInitiallyAllowed: false, restoringSavedGatewayRoute: true)
        let previous = OpenClawAppModelRegistry.appModel
        OpenClawAppModelRegistry.appModel = model
        defer { OpenClawAppModelRegistry.appModel = previous }
        let store = try #require(await model.prepareChatOfflineStore())
        let routing = try #require(OpenClawChatSessionRoutingIdentity(
            scope: "per-sender", mainSessionKey: "inbox", defaultAgentID: "research"))
        await store.storeSessionRoutingIdentity(routing)
        await store.storeAgentIdentities([
            .init(
                agentID: "research",
                rosterName: "Research",
                identityName: nil,
                emoji: nil,
                isDefault: true,
                avatar: nil),
            .init(
                agentID: "writing",
                rosterName: "Writing",
                identityName: "Editor",
                emoji: nil,
                isDefault: false,
                avatar: nil),
        ])
        let query = ShortcutAgent.defaultQuery
        let agents = try await query.suggestedEntities()
        #expect(agents.map(\.name) == ["Research", "Editor"])
        let matches = try await query.entities(matching: "edit")
        let chosen = try #require(matches.first)
        #expect(chosen.agentID == "writing")
        intent.agent = try await query.entities(for: [chosen.id]).first
        let defaults = UserDefaults.standard
        let previousEnabled = defaults.object(forKey: LiveActivityPreference.key)
        defaults.set(true, forKey: LiveActivityPreference.key)
        defer {
            LiveActivityManager.shared.endActivity(reason: "test")
            defaults.set(previousEnabled, forKey: LiveActivityPreference.key)
        }
        let manager = LiveActivityManager.shared
        let gatewayID = try #require(model.chatTranscriptCacheGatewayID)
        model.activeGatewayConnectConfig = GatewayConnectConfig(
            url: server.url(),
            stableID: gatewayID,
            tls: nil,
            token: "fixture-token",
            bootstrapToken: nil,
            password: nil,
            nodeOptions: ShareGatewayRelaySettings.connectOptions(gatewayStableID: gatewayID))
        model._test_setGatewayLoopTasks(node: nil, operator: Task {})
        defer {
            model._test_setGatewayLoopTasks(node: nil)
            model.setScenePhase(.active)
        }
        var otherTurn = LiveActivityTurnInput(
            turn: OpenClawChatLiveTurn(sessionKey: "agent:research:main", isActive: true),
            approval: nil,
            isConnected: true)
        manager.updateTurn(otherTurn)
        let start = ContinuousClock.now
        _ = try await intent.perform()
        let elapsed = start.duration(to: .now)
        #expect(elapsed < .seconds(2))
        otherTurn.isConnected = false
        manager.updateTurn(otherTurn)
        #expect(server.roles == ["node"])
        #expect(model.selectedAgentId == "research")
        #expect(ShareGatewayRelaySettings.loadConfig()?.sessionKey == "agent:research:main")
        let activity = try #require(Activity<OpenClawActivityAttributes>.activities.first {
            $0.attributes.sessionKey == chosen.sessionKey && $0.activityState == .active
        })
        try await self.awaitPhase(.accepted, on: activity)
        let receipt = OpenClawActivityPresentation(state: activity.content.state)
        #expect(receipt.compactMark == .accepted)
        #expect(receipt.lockLines.first?.indicator == .accepted)
        let other = LiveActivityPayload.attributes(
            agentName: chosen.name,
            sessionKey: chosen.sessionKey,
            gatewayID: "different-gateway")
        let request = model.openChatRequestID
        try model.openLiveActivityChat(#require(OpenClawActivityLink.url(for: other)))
        #expect(model.openChatRequestID == request)
        #expect(model.selectedAgentId == "research")
        try model.openLiveActivityChat(#require(OpenClawActivityLink.url(for: activity.attributes)))
        #expect(model.liveActivityChatRequestID == request + 1)
        #expect(model.selectedAgentId == "writing")
        #expect(model.chatSessionKey == "agent:writing:inbox")
        manager.updateTurn(LiveActivityTurnInput(
            turn: OpenClawChatLiveTurn(sessionKey: chosen.sessionKey, isActive: true),
            approval: nil,
            isConnected: true))
        try await self.awaitPhase(.thinking, on: activity)
        model.setSelectedAgentId("research")
        model.gatewayAgents = [.init(id: "research", name: "Research", identity: nil)]
        await #expect(throws: ShortcutChatRun.SendError.agentUnavailable) { try await intent.perform() }
        await #expect(throws: ShortcutChatRun.SendError.agentUnavailable) {
            try await query.entities(for: [chosen.id])
        }
        #expect(server.roles == ["node"])
        await store.storeAgentIdentities([])
    }
}
