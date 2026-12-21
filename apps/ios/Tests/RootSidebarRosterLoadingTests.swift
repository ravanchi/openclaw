import Foundation
import OpenClawChatUI
import OpenClawKit
import OpenClawProtocol
import Synchronization
import Testing
@testable import OpenClaw

@Suite(.testWaitLimit)
@MainActor
struct RootSidebarRosterLoadingTests {
    private struct Request: Decodable, Sendable {
        struct Params: Decodable, Sendable {
            let offset: Int
            let limit: Int
            let agentId: String?
            let includeAgentActivity: Bool?
            let includeActivitySummary: Bool?
            let archived: Bool?
            let search: String?
            let includeDerivedTitles: Bool?
            let ifRowsRevision: String?
            let rowMode: String?
        }

        let id: String
        let method: String
        let params: Params
    }

    private actor Requests {
        var values: [Request] = []
        var methods: [String] = []
        var cronReplies: [String]

        init(cronReplies: [String]) {
            self.cronReplies = cronReplies
        }

        func recordMethod(_ method: String) {
            self.methods.append(method)
        }

        func nextCronReply() -> String {
            self.cronReplies.isEmpty ? "[]" : self.cronReplies.removeFirst()
        }

        nonisolated static func auditParams(_ message: URLSessionWebSocketTask.Message)
            throws -> AuditActivityListParams
        {
            struct AuditRequest: Decodable {
                let params: AuditActivityListParams
            }
            return try JSONDecoder().decode(AuditRequest.self, from: self.data(message)).params
        }

        private nonisolated static func data(_ message: URLSessionWebSocketTask.Message) throws -> Data {
            switch message {
            case let .data(value): value
            case let .string(value): Data(value.utf8)
            @unknown default: throw URLError(.cannotParseResponse)
            }
        }

        func record(_ message: URLSessionWebSocketTask.Message) throws -> Request {
            let request = try JSONDecoder().decode(Request.self, from: Self.data(message))
            self.values.append(request)
            return request
        }
    }

    @Test func `sidebar refresh keeps cron attention without requesting the retired overview`() async throws {
        let cron = #"""
        {"jobs":[{
          "id":"briefing","name":"Briefing","enabled":true,"deleteAfterRun":false,
          "createdAtMs":1,"updatedAtMs":1,"configRevision":"test-revision",
          "schedule":{"kind":"every","everyMs":60000},"sessionTarget":"isolated","wakeMode":"now",
          "payload":{"kind":"agentTurn","message":"Briefing"},"state":{},
          "lastRunStatus":"error","nextRunAtMs":1
        }],"hasMore":false}
        """#
        try await self.withGateway(
            reply: { Self.page(offset: $0, total: 1, archived: false) },
            cronReplies: [cron, "[]"])
        {
            appModel, requests in
            let model = RootSidebarModel()
            await model.refresh(appModel: appModel)

            #expect(model.sessionErrorText == nil)
            #expect(model.sessions.map(\.key) == ["agent:alpha:session-0"])
            #expect(model.cronJobs.map(\.id) == ["briefing"])
            #expect(model.failedCronJobCount == 1)
            #expect(model.overdueCronJobCount == 1)
            #expect(await requests.methods.filter { $0 == "cron.list" }.count == 1)
            #expect(await !requests.methods.contains("usage.cost"))

            // An unavailable cron response keeps the last known attention state.
            await model.refresh(appModel: appModel)
            #expect(model.cronJobs.map(\.id) == ["briefing"])
            #expect(model.failedCronJobCount == 1)
            #expect(await requests.methods.filter { $0 == "cron.list" }.count == 2)

            appModel.apply(.dropped, to: .operator, route: nil)
            await model.refresh(appModel: appModel)
            #expect(model.cronJobs.map(\.id) == ["briefing"])
            #expect(await requests.methods.filter { $0 == "cron.list" }.count == 2)
        }
    }

    @Test func `home orders upcoming automations across agents and hides them on disconnect`() async throws {
        func job(_ id: String, agent: String, next: Int?, enabled: Bool = true) -> String {
            let timing = next.map { #","nextRunAtMs":\#($0)"# } ?? ""
            return #"""
            {"id":"\#(id)","name":"\#(id)","agentId":"\#(agent)","enabled":\#(enabled),
             "createdAtMs":1,"updatedAtMs":1,"schedule":{"kind":"every","everyMs":60000},
             "sessionTarget":"isolated","wakeMode":"now","payload":{"kind":"agentTurn"},"state":{}\#(timing)}
            """#
        }
        let jobs = [
            job("later", agent: "alpha", next: 3000),
            job("paused", agent: "alpha", next: 1500, enabled: false),
            job("past", agent: "beta", next: 500),
            job("unscheduled", agent: "beta", next: nil),
            job("sooner", agent: "beta", next: 2000),
        ].joined(separator: ",")
        try await self.withGateway(
            reply: { Self.page(offset: $0, total: 1, archived: false) },
            cronReplies: [#"{"jobs":[\#(jobs)],"hasMore":false}"#])
        {
            appModel, requests in
            let model = RootSidebarModel()
            await model.refresh(appModel: appModel)
            let now = Date(timeIntervalSince1970: 1)
            let upcoming = model.upcomingHomeJobs(appModel: appModel, now: now)
            #expect(upcoming.map(\.job.id) == ["sooner", "later"])
            #expect(upcoming.map(\.nextRun.timeIntervalSince1970) == [2, 3])
            #expect(await requests.methods.filter { $0 == "cron.list" }.count == 1)
            appModel.apply(.dropped, to: .operator, route: nil)
            #expect(model.upcomingHomeJobs(appModel: appModel, now: now).isEmpty)
        }
    }

    @Test func `home requests cached recaps on every page across agents`() async throws {
        try await self.withGateway(reply: { offset in
            if offset == 0 {
                return #"""
                {"sessions":[{"key":"agent:alpha:main","agentId":"alpha","kind":"direct"}],
                 "totalCount":3,"nextOffset":1,"hasMore":true}
                """#
            }
            return #"""
            {"sessions":[
              {"key":"agent:research:main","agentId":"research","kind":"direct","hasActiveRun":true},
              {"key":"agent:research:notes","kind":"direct","updatedAt":500,
               "activitySummary":{"state":"current","text":"Compared the interviews.","updatedAt":501}}
            ],"totalCount":3,"hasMore":false}
            """#
        }) { app, requests in
            app.gatewayAgents = [.init(id: "alpha"), .init(id: "research")]
            let snapshot = try await app.loadHomeSessions()
            #expect(snapshot.rows.map(\.key) == ["agent:alpha:main", "agent:research:main", "agent:research:notes"])
            #expect(snapshot.rows.filter(SessionListGrouping.isWorking).map(\.key) == ["agent:research:main"])
            #expect(snapshot.rows.last?.activitySummary?.text == "Compared the interviews.")
            #expect(!snapshot.partial)
            let reads = await requests.values
            #expect(reads.map(\.params.offset) == [0, 1])
            #expect(reads.allSatisfy { $0.params.agentId == nil && $0.params.includeAgentActivity == nil })
            #expect(reads.allSatisfy { $0.params.includeActivitySummary == true })
            #expect(app.chatAgentId == "alpha")
        }
    }

    @Test func `home retains sessions on gateways without cached recaps`() async throws {
        try await self.withGateway(
            reply: { Self.page(offset: $0, total: 2) },
            listError: "invalid sessions.list params: at root: unexpected property 'includeActivitySummary'")
        { app, requests in
            app.gatewayAgents = [.init(id: "alpha")]
            let snapshot = try await app.loadHomeSessions()
            #expect(snapshot.rows.count == 2)
            let reads = await requests.values
            #expect(reads.map(\.params.includeActivitySummary) == [true, nil])
            #expect(reads.allSatisfy { $0.params.ifRowsRevision == "" })
        }
    }

    private nonisolated static func event(_ id: Int, started: Bool = false) -> String {
        let action = started ? "started" : "finished"
        let status = started ? "started" : "succeeded"
        return #"""
        {"schemaVersion":1,"eventType":"agent_run","kind":"agent_run","eventId":"event-\#(id)",
         "sequence":\#(id),"sourceSequence":\#(id),"occurredAt":\#(id * 1000),"redaction":"metadata_only",
         "actor":{"type":"agent","id":"beta"},"agentId":"beta","sessionKey":"agent:beta:main",
         "runId":"run-\#(id)","action":"agent.run.\#(action)","status":"\#(status)"}
        """#
    }

    @Test func `home receives finished runs before the fallback poll and retries late audit writes`() async throws {
        let reads = Mutex(0)
        @Sendable func auditReply(_: AuditActivityListParams) -> String {
            let count = reads.withLock {
                $0 += 1
                return $0
            }
            if count < 3 { return #"{"events":[]}"# }
            return #"{"events":[\#(Self.event(count - 2))]}"#
        }
        try await self.withGateway(reply: { _ in "[]" }, auditReply: auditReply, run: { app, _ in
            let history = HomeRunHistory()
            let model = RootSidebarModel()
            let watch = Task { await model.observeHomeRunHistory(history, appModel: app) }
            defer { watch.cancel() }
            try await TestWait.observed("initial audit page") { history.runs != nil }
            let start = ContinuousClock.now
            for phase in ["start", "model", "end"] {
                let frame = EventFrame(type: "event", event: "sessions.changed", payload: AnyCodable([
                    "sessionKey": "agent:beta:main", "agentId": "beta", "runId": "run-1", "phase": phase,
                ]))
                _ = await model.handleSessionEvent(frame, appModel: app)
                if phase != "end" { #expect(reads.withLock { $0 } == 1) }
            }
            try await TestWait.observed("finished chat after delayed audit write") {
                history.runs?.first?.runid == "run-1"
            }
            try #require(start.duration(to: .now) < .seconds(10))
            let cron = EventFrame(type: "event", event: "cron", payload: AnyCodable(["action": "finished"]))
            _ = await model.handleSessionEvent(cron, appModel: app)
            try await TestWait.observed("finished schedule") { history.runs?.first?.runid == "run-2" }
            #expect(reads.withLock { $0 } == 4)
        })
    }

    @Test func `home pages finished runs across agents and preserves older events on refresh`() async throws {
        try await self.withGateway(reply: { _ in "[]" }, auditReply: { params in
            #expect(params.kind?.value as? String == "agent_run")
            #expect(params.agentid == nil)
            #expect(params.limit == 40)
            if let cursor = params.cursor {
                #expect(cursor == "older")
                return #"{"events":[\#(Self.event(2)),\#(Self.event(1))]}"#
            }
            return #"{"events":[\#(Self.event(3, started: true)),\#(Self.event(2))],"nextCursor":"older"}"#
        }) { app, _ in
            let history = HomeRunHistory()
            await history.load(app: app)
            #expect(history.runs?.map(\.eventid) == ["event-2"])
            await history.load(app: app, older: true)
            await history.load(app: app)
            #expect(history.nextCursor == nil)
            let runs = try #require(history.runs)
            #expect(runs.map(\.eventid) == ["event-2", "event-1"])
            var row = OpenClawChatSessionEntry(key: "agent:beta:main")
            row.lastRunId = "run-2"
            row.activitySummary = .init(state: "current", text: "Latest recap.")
            let items = HomeActivity.timeline(runs, sessions: [row], jobs: [], app: app)
            #expect(items.map(\.date.timeIntervalSince1970) == [2, 1])
            #expect(items.map(\.recap) == ["Latest recap.", nil])
            row.incognito = true
            #expect(HomeActivity.timeline(runs, sessions: [row], jobs: [], app: app).isEmpty)
        }
    }

    @Test func `unavailable audit history allows recent chat fallback`() async throws {
        try await self.withGateway(reply: { _ in "[]" }) { app, _ in
            let history = HomeRunHistory()
            await history.load(app: app)
            #expect(history.failed)
            #expect(history.runs == nil)
        }
    }

    @Test func `activity uses the last activity time and only current summaries`() throws {
        var row = OpenClawChatSessionEntry(key: "agent:alpha:main")
        row.updatedAt = 9000
        row.lastActivityAt = 5000
        row.activitySummary = .init(state: "current", text: "  Compared the interviews. ")
        let entry = try #require(HomeActivity(row, waiting: []))
        #expect(entry.date == Date(timeIntervalSince1970: 5))
        #expect(entry.recap == "Compared the interviews.")
        for state in ["stale", "updating", "unavailable"] {
            row.activitySummary = .init(state: state, text: "Previous results.")
            let fallback = try #require(HomeActivity(row, waiting: []))
            #expect(fallback.recap == nil)
        }
        row.activitySummary = nil
        row.lastActivityAt = nil
        #expect(HomeActivity(row, waiting: [])?.date == Date(timeIntervalSince1970: 9))
        #expect(HomeActivity(row, waiting: [row.key]) == nil)
        row.hasActiveSubagentRun = true
        #expect(HomeActivity(row, waiting: []) == nil)
        row.hasActiveSubagentRun = false
        row.incognito = true
        #expect(HomeActivity(row, waiting: []) == nil)
    }

    @Test func `home times only the active run with a valid start`() {
        let now = Date(timeIntervalSince1970: 20)
        var row = OpenClawChatSessionEntry(key: "agent:research:main")
        row.hasActiveRun = true
        row.updatedAt = 19000
        #expect(HomeActivity.runStart(for: row, now: now) == nil)
        row.startedAt = 10000
        #expect(HomeActivity.runStart(for: row, now: now) == Date(timeIntervalSince1970: 10))
        row.endedAt = 12000
        #expect(HomeActivity.runStart(for: row, now: now) == nil)
        row.startedAt = 21000
        #expect(HomeActivity.runStart(for: row, now: now) == nil)
        row.startedAt = 15000
        row.hasActiveRun = false
        row.hasActiveSubagentRun = true
        #expect(HomeActivity.runStart(for: row, now: now) == nil)
    }

    @Test func `home receives live progress for other agents without reloading sessions`() async throws {
        let run = Mutex("launch")
        try await self.withGateway(reply: { _ in
            let id = run.withLock { $0 }
            return #"""
            {"sessions":[{"key":"agent:research:main","agentId":"research","hasActiveRun":true,"activeRunIds":["\#(id)"]}]}
            """#
        }) { app, requests in
            app.gatewayAgents = [.init(id: "alpha"), .init(id: "research")]
            let model = RootSidebarModel()
            let (snapshots, updates) = AsyncStream<HomeSessions>.makeStream()
            var iterator = snapshots.makeAsyncIterator()
            let watch = Task {
                await model.observeHomeSessions(appModel: app) { updates.yield($0) }
            }
            defer { watch.cancel() }
            _ = await iterator.next()
            let digest = SessionObserverDigest(
                sessionkey: "agent:research:main",
                runid: "launch",
                revision: 2,
                updatedat: 500,
                headline: "Checking the calendar",
                health: .onTrack)
            let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(digest))
            _ = await model.handleSessionEvent(EventFrame(
                type: "event", event: "session.observer", payload: AnyCodable(payload)), appModel: app)
            let live = await iterator.next()
            #expect(live?.rows.first?.observerDigest?.headline == "Checking the calendar")
            #expect(await requests.values.count == 1)
            model.refreshHomeSessions()
            let refreshed = await iterator.next()
            #expect(refreshed?.rows.first?.observerDigest?.headline == "Checking the calendar")
            run.withLock { $0 = "replacement" }
            model.refreshHomeSessions()
            let replaced = await iterator.next()
            #expect(replaced?.rows.first?.observerDigest == nil)
            #expect(app.chatAgentId == "alpha")
        }
    }

    @Test func `sidebar status filter loads archives across agents only on demand`() async throws {
        try await self.withGateway(reply: { _ in
            #"""
            {"sessions":[{"key":"agent:alpha:work","agentId":"alpha","archived":true},
                         {"key":"agent:research:notes","agentId":"research","archived":true}]}
            """#
        }) { app, requests in
            app.gatewayAgents = [.init(id: "alpha"), .init(id: "research")]
            let filter = SessionStatusFilter()
            for scope in [SessionStatusScope.active, .snoozed, .automations] {
                filter.scope = scope
                await filter.loadArchived(appModel: app, allAgents: true)
            }
            #expect(await requests.values.isEmpty)
            filter.scope = .archived
            await filter.loadArchived(appModel: app, allAgents: true)
            #expect(await requests.values.count == 1)
            #expect(await requests.values.first?.params.archived == true)
            #expect(await requests.values.first?.params.agentId == nil)
            #expect(filter.archived.map(\.key) == ["agent:alpha:work", "agent:research:notes"])
            #expect(app.chatAgentId == "alpha")
        }
    }

    @Test func `sidebar shares the home roster across chat switches within a gateway`() async throws {
        try await self.withGateway(reply: { _ in
            #"""
            {"sessions":[{"key":"agent:alpha:main","agentId":"alpha"},{"key":"agent:research:notes","agentId":"research"}]}
            """#
        }) { app, requests in
            app.gatewayAgents = [.init(id: "alpha"), .init(id: "research")]
            let model = RootSidebarModel()
            let scope = try #require(HomeSessions.Scope(app))
            let watch = Task { await model.observeAllAgentSessions(appModel: app, scope: scope) }
            defer { watch.cancel() }
            try await TestWait.observed("both agents loaded") { model.allAgentSessions(for: app)?.rows.count == 2 }
            #expect(model.sidebarAgentFilter == nil)
            model.sidebarAgentFilter = "alpha"
            app.selectedAgentId = "research"
            #expect(model.sidebarAgentFilter == "alpha")
            #expect(HomeSessions.Scope(app) == scope)
            #expect(model.allAgentSessions(for: app)?.rows.count == 2)
            #expect(await requests.values.count == 1)
            #expect(await requests.values.first?.params.agentId == nil)
            app.connectedGatewayID = "manual|other-roster-test|1"
            #expect(model.allAgentSessions(for: app) == nil)
        }
    }

    @Test func `home follows other agent without changing focus`() async throws {
        let running = Mutex(false)
        try await self.withGateway(reply: { _ in
            let busy = running.withLock { $0 }
            return #"""
            {"sessions":[{"key":"agent:research:main","agentId":"research","hasActiveRun":\#(busy)}]}
            """#
        }) { app, requests in
            app.gatewayAgents = [.init(id: "alpha"), .init(id: "research")]
            let model = RootSidebarModel()
            let (snapshots, updates) = AsyncStream<HomeSessions>.makeStream()
            var iterator = snapshots.makeAsyncIterator()
            let watch = Task {
                await model.observeHomeSessions(appModel: app) { updates.yield($0) }
            }
            defer { watch.cancel() }
            let initial = await iterator.next()
            #expect(initial?.rows.filter(SessionListGrouping.isWorking).isEmpty == true)
            for busy in [true, false] {
                running.withLock { $0 = busy }
                let frame = EventFrame(type: "event", event: "sessions.changed", payload: AnyCodable([
                    "sessionKey": "agent:research:main", "agentId": "research",
                    "reason": "lifecycle", "phase": busy ? "start" : "end",
                ]))
                _ = await model.handleSessionEvent(frame, appModel: app)
                let snapshot = await iterator.next()
                let working = snapshot?.rows.filter(SessionListGrouping.isWorking).map(\.key)
                #expect(working == (busy ? ["agent:research:main"] : []))
                #expect(snapshot?.rows.first?.hasActiveRun == busy)
                #expect(app.chatAgentId == "alpha")
            }
            #expect(await requests.values.filter { $0.params.agentId == nil }.count == 3)
        }
    }

    @Test func newSessionReadsOnlyItsOwnRosterRow() async throws {
        let key = "agent:alpha:session-401"
        let event = Self.createdSessionEvent(401)
        let total = Mutex(401)
        try await self.withGateway(
            reply: { Self.page(offset: $0, total: total.withLock { $0 }, archived: false) },
            searchReply: { _ in Self.page(offset: 0, total: 1, archived: false, start: 401) },
            subscribeEvent: event,
            run: { appModel, requests in
                let model = RootSidebarModel()
                await model.refresh(appModel: appModel)
                try #require(model.sessions.count == 401 && model.isSessionRosterComplete)
                let initial = await requests.values.count
                total.withLock { $0 = 402 }
                let events = Task { await model.observeSessionEvents(appModel: appModel) }
                defer { events.cancel() }
                try await TestWait.observed("new session in sidebar") { model.sessions.contains { $0.key == key } }
                #expect(model.sessions.first { $0.key == key }?.label == "Session 401")
                let reads = await requests.values.dropFirst(initial)
                #expect(reads.map(\.params.limit) == [1])
                #expect(reads.map(\.params.search) == [key])
                #expect(reads.allSatisfy { $0.params.agentId == "alpha" && $0.params.includeDerivedTitles == true })
            })
    }

    @Test func missingRowRequiresCurrentRosterMembership() async throws {
        let requested = AsyncTestGate()
        let release = AsyncTestGate()
        try await self.withGateway(
            reply: { Self.page(offset: $0, total: 1, archived: false) },
            searchReply: { key in
                // The first session was archived before the lookup. The second response is held across a viewer switch.
                if key.hasSuffix(":session-1") { return Self.page(offset: 0, total: 0) }
                requested.open()
                await release.wait()
                return Self.page(offset: 0, total: 1, archived: false, start: 2)
            },
            run: { appModel, requests in
                let model = RootSidebarModel()
                await model.refresh(appModel: appModel)
                try #require(model.sessions.count == 1 && model.isSessionRosterComplete)
                func deliver(_ index: Int) async throws {
                    let frame = try JSONDecoder().decode(
                        EventFrame.self,
                        from: Data(Self.createdSessionEvent(index).utf8))
                    _ = await model.handleSessionEvent(frame, appModel: appModel)
                }
                try await deliver(1)
                #expect(model.sessions.map(\.key) == ["agent:alpha:session-0"])
                let pending = Task { try await deliver(2) }
                defer {
                    release.open()
                    pending.cancel()
                }
                try await requested.wait("second row lookup")
                appModel.apply(.connected(.init(profileID: "other-viewer")), to: .operator, route: nil)
                release.open()
                try await TestWait.value(of: pending, "retired row response")
                #expect(model.sessions.map(\.key) == ["agent:alpha:session-0"])
                #expect(await requests.values.map(\.params.limit) == [200, 1, 1])
            })
    }

    private nonisolated static func createdSessionEvent(_ index: Int) -> String {
        let key = "agent:alpha:session-\(index)"
        return #"""
        {"type":"event","event":"sessions.changed","payload":{"sessionKey":"\#(key)","reason":"create",
        "session":{"key":"\#(key)","sessionId":"id-\#(index)","kind":"direct"}}}
        """#
    }

    @Test(arguments: [false, true])
    func `roster owner decodes all wire pages without changing request scope`(packed: Bool) async throws {
        try await self.withGateway(reply: { offset in
            Self.page(offset: offset, total: 401, packed: packed, includePageCategory: true)
        }) { appModel, requests in
            let roster = try await appModel.loadChatSessionRoster(limit: 200, archived: true)

            #expect(roster.sessions.count == 401)
            #expect(roster.sessions.first?.key == "agent:alpha:session-0")
            #expect(roster.sessions.last?.key == "agent:alpha:session-400")
            #expect(roster.totalCount == 401)
            #expect(roster.isComplete)
            #expect(!roster.isCached)
            #expect(roster.sessions.allSatisfy { $0.agentId == "alpha" && $0.archived == true })
            #expect(roster.sessions[0].category == "Page 0")
            #expect(roster.sessions[200].category == "Page 200")
            #expect(roster.sessions[400].category == "Page 400")
            let captured = await requests.values
            #expect(captured.map(\.params.offset) == [0, 200, 400])
            #expect(captured.allSatisfy {
                $0.method == "sessions.list" && $0.params.limit == 200 &&
                    $0.params.agentId == "alpha" && $0.params.archived == true &&
                    $0.params.includeDerivedTitles == true && $0.params.ifRowsRevision == "" &&
                    $0.params.rowMode == nil
            })
        }
    }

    @Test(arguments: [
        "invalid sessions.list params: at root: unexpected property 'ifRowsRevision'",
        "missing scope: operator.read",
    ])
    func `roster retries only an unsupported shared facts parameter`(message: String) async throws {
        try await self.withGateway(
            reply: { Self.page(offset: $0, total: 2) }, listError: message)
        { appModel, requests in
            if message.contains("unexpected property") {
                let roster = try await appModel.loadChatSessionRoster(limit: 200, archived: true)
                #expect(roster.sessions.count == 2 && roster.isComplete)
                let values = await requests.values
                #expect(values.map(\.params.ifRowsRevision) == ["", nil])
                #expect(values.allSatisfy {
                    $0.params.offset == 0 && $0.params.limit == 200 && $0.params.archived == true &&
                        $0.params.agentId == "alpha" && $0.params.includeDerivedTitles == true &&
                        $0.params.rowMode == nil
                })
            } else {
                await #expect(throws: GatewayResponseError.self) {
                    try await appModel.loadChatSessionRoster(limit: 200, archived: true)
                }
                #expect(await requests.values.count == 1)
            }
        }
    }

    @Test(arguments: [0, 200])
    func `malformed wire page throws first or retains earlier decoded rows`(failedOffset: Int) async throws {
        try await self.withGateway(reply: { offset in
            offset == failedOffset ? #"{"sessions":false}"# : Self.page(offset: offset, total: 401)
        }) { appModel, requests in
            if failedOffset == 0 {
                await #expect(throws: DecodingError.self) {
                    try await appModel.loadChatSessionRoster(limit: 200, archived: true)
                }
                #expect(await requests.values.count == 1)
            } else {
                let roster = try await appModel.loadChatSessionRoster(limit: 200, archived: true)
                #expect(roster.sessions.count == 200)
                #expect(roster.sessions.last?.key == "agent:alpha:session-199")
                #expect(roster.totalCount == 401)
                #expect(!roster.isComplete)
                #expect(!roster.isCached)
                #expect(roster.incompleteLoadMessage != nil)
                #expect(await requests.values.count == 2)
            }
        }
    }

    private enum Interruption: CaseIterable, Sendable {
        case agent, gateway, connection, cancellation
    }

    @Test(arguments: Interruption.allCases)
    private func `retired or cancelled roster cannot publish a partial success`(
        interruption: Interruption) async throws
    {
        let secondPageRequested = AsyncTestGate()
        let releaseSecondPage = AsyncTestGate()
        try await self.withGateway(reply: { offset in
            if offset == 200 {
                secondPageRequested.open()
                await releaseSecondPage.wait()
            }
            return Self.page(offset: offset, total: 201)
        }) { appModel, requests in
            let task = Task { try await appModel.loadChatSessionRoster(limit: 200, archived: true) }
            defer {
                task.cancel()
                releaseSecondPage.open()
            }
            try await secondPageRequested.wait("second roster page request")
            switch interruption {
            case .agent: appModel.selectedAgentId = "beta"
            case .gateway: appModel.connectedGatewayID = "manual|other-roster-test|1"
            case .connection: await appModel.operatorSession.disconnect()
            case .cancellation: task.cancel()
            }
            releaseSecondPage.open()

            await #expect(throws: CancellationError.self) {
                try await TestWait.value(of: task, "interrupted roster load")
            }
            #expect(await requests.values.count == 2)
        }
    }

    private nonisolated static func page(
        offset: Int, total: Int, archived: Bool = true, start: Int = 0, packed: Bool = false,
        includePageCategory: Bool = false) -> String
    {
        let end = min(offset + 200, total)
        let category = includePageCategory ? #","category":"Page \#(offset)""# : ""
        let facts = #""agentId":"alpha","archived":\#(archived)\#(category)"#
        let rows = ((start + offset)..<(start + end)).map {
            #"""
            {"key":"agent:alpha:session-\#($0)","kind":"direct",
            "sessionId":"id-\#($0)","label":"Session \#($0)",\#(packed ? "\"sharedFacts\":[0]" : facts)}
            """#
        }.joined(separator: ",")
        let shared = packed ? #","sharedFacts":[{\#(facts)}]"# : ""
        return #"{"sessions":[\#(rows)],"totalCount":\#(total),"nextOffset":\#(end),"hasMore":\#(end < total)\#(shared)}"#
    }

    private func withGateway(
        reply: @escaping @Sendable (Int) async -> String,
        cronReplies: [String] = [],
        auditReply: (@Sendable (AuditActivityListParams) -> String)? = nil,
        searchReply: (@Sendable (String) async -> String)? = nil,
        subscribeEvent: String? = nil,
        listError: String? = nil,
        run: @MainActor (NodeAppModel, Requests) async throws -> Void) async throws
    {
        let requests = Requests(cronReplies: cronReplies)
        let socketSession = GatewayTestWebSocketSession(taskFactory: {
            GatewayTestWebSocketTask(sendHook: { socket, message, sendIndex in
                guard sendIndex > 0 else { return }
                let method = try #require(GatewayWebSocketTestSupport.requestMethod(from: message))
                await requests.recordMethod(method)
                guard method == "sessions.list" else {
                    let id = try #require(GatewayWebSocketTestSupport.requestID(from: message))
                    let payload = if method == "cron.list" {
                        await requests.nextCronReply()
                    } else if method == "audit.activity.list", let auditReply {
                        try auditReply(Requests.auditParams(message))
                    } else if method == "usage.cost" {
                        #"{"daily":[],"totals":{"totalCost":1}}"#
                    } else {
                        "[]"
                    }
                    socket.emitReceiveSuccess(.data(Data(
                        #"{"type":"res","id":"\#(id)","ok":true,"payload":\#(payload)}"#.utf8)))
                    if method == "sessions.subscribe", let subscribeEvent {
                        socket.emitReceiveSuccess(.string(subscribeEvent))
                    }
                    return
                }
                let request = try await requests.record(message)
                if let listError, listError.contains("includeActivitySummary")
                    ? request.params.includeActivitySummary == true : request.params.ifRowsRevision != nil
                {
                    socket.emitReceiveSuccess(.data(Data(
                        #"{"type":"res","id":"\#(request.id)","ok":false,"error":{"code":"INVALID_REQUEST","message":"\#(listError)"}}"#
                            .utf8)))
                    return
                }
                let payload = if let search = request.params.search, let searchReply {
                    await searchReply(search)
                } else {
                    await reply(request.params.offset)
                }
                socket.emitReceiveSuccess(.data(Data(
                    #"{"type":"res","id":"\#(request.id)","ok":true,"payload":\#(payload)}"#.utf8)))
            })
        })
        let appModel = NodeAppModel()
        appModel.connectedGatewayID = "manual|roster-test|1"
        appModel.gatewayDefaultAgentId = "alpha"
        appModel.selectedAgentId = "alpha"
        let gateway = appModel.operatorSession
        var options = GatewayWebSocketTestSupport.identityFreeOperatorConnectOptions
        options.allowStoredDeviceAuth = false
        options.deviceAuthGatewayID = appModel.connectedGatewayID
        do {
            try await gateway.connect(
                url: #require(URL(string: "ws://roster-test.invalid")),
                credentials: .init(),
                connectOptions: options,
                sessionBox: WebSocketSessionBox(session: socketSession),
                onConnected: {},
                onDisconnected: { _ in },
                onInvoke: { BridgeInvokeResponse(id: $0.id, ok: true) })
            appModel.apply(.connected(GatewaySessionInfo(profileID: "viewer")), to: .operator, route: nil)
            try #require(appModel.chatDeliveryAgentId == "alpha")
            try await run(appModel, requests)
            await gateway.disconnect()
        } catch {
            await gateway.disconnect()
            throw error
        }
    }
}
