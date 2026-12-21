import Foundation
import OpenClawKit
import OpenClawProtocol

/// The form owns a captured operator route. Never resolve it again when Save is tapped.
struct AutomationGateway {
    typealias Params = [String: OpenClawProtocol.AnyCodable]
    let request: @MainActor (String, Params) async throws -> Data
    let canManage: Bool
    let drafts: OperatorDrafts

    @MainActor static func connected(_ app: NodeAppModel, gatewayID: String?) async -> Self? {
        // The sidebar has no Gateway ID in screenshot mode; Chat Info passes the fixture's.
        if app.isLocalChatFixtureEnabled, gatewayID == nil || gatewayID == ScreenshotFixtureMode.gatewayID {
            return Self(
                request: { try ScreenshotFixtureMode.automationResponse($0, $1) },
                canManage: true,
                drafts: OperatorDrafts())
        }
        guard let gatewayID, let drafts = app.operatorDrafts,
              let route = await app.operatorSession.currentRoute(ifGatewayID: gatewayID) else { return nil }
        let session = app.operatorSession
        return Self(
            request: { method, params in
                try await session.request(method: method, params: params, ifCurrentRoute: route)
            },
            canManage: app.hasOperatorAdminScope,
            drafts: drafts)
    }

    @MainActor func read<T: Decodable & Sendable>(
        _ type: T.Type,
        _ method: String,
        _ params: Params) async throws -> T
    {
        try await GatewayPayloadDecoding.decode(type, from: self.request(method, params))
    }

    struct Page: Decodable, Sendable {
        let jobs: [ChatInfoAutomation]
        let hasMore: Bool
        let nextOffset: Int?
        let snapshotRevision: String
    }

    @MainActor func listPage(offset: Int, revision: String?, agentID: String? = nil) async throws -> Page {
        var params: Params = [
            "compact": .init(true), "includeDisabled": .init(true), "limit": .init(100),
            "offset": .init(offset), "sortBy": .init("name"), "sortDir": .init("asc"),
        ]
        if let agentID { params["agentId"] = .init(agentID) }
        let page = try await self.read(Page.self, "cron.list", params)
        guard !page.hasMore || (page.nextOffset ?? 0) > offset,
              offset == 0 || revision == page.snapshotRevision else { throw AutomationFormError.changed }
        return page
    }

    struct Definition: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        var displayName: String?
        let enabled: Bool
        let sessionTarget: String
        let payload: Params
        var payloadSource: Params?
        let schedule: Params
        let configRevision: String?
        var agentId: String?
        var state: State?

        struct State: Decodable, Sendable {
            var nextRunAtMs: Int64?
            var runningAtMs: Int64?
            var lastRunStatus: String?
        }

        /// The model pinned on the automation; nil means the agent's default.
        var model: String? {
            self.payload["model"]?.stringValue?.trimmedNonEmpty
        }

        var title: String {
            self.displayName ?? self.name
        }

        var instructionsKey: String? {
            guard self.payloadSource == nil else { return nil }
            switch self.payload["kind"]?.stringValue {
            case "agentTurn": return "message"
            case "systemEvent": return "text"
            default: return nil
            }
        }

        func revisionParams() throws -> Params {
            guard let rev = self.configRevision, !rev.isEmpty else { throw AutomationFormError.noRevision }
            return ["id": .init(self.id), "expectedConfigRevision": .init(rev)]
        }
    }

    struct Runs: Decodable, Sendable {
        struct Entry: Decodable, Sendable {
            let ts: Int64
            var runAtMs: Int64?
            var durationMs: Int64?
            var status: String?
            var summary: String?
            var error: String?
            var model: String?
            var provider: String?

            var date: Date {
                Date(timeIntervalSince1970: Double(self.runAtMs ?? self.ts) / 1000)
            }
        }

        let entries: [Entry]
        let nextOffset: Int?
    }

    struct RemoveResult: Decodable, Sendable { let removed: Bool }
    @MainActor func runNow(id: String) async throws -> String {
        struct RunResult: Decodable, Sendable {
            let enqueued: Bool?
            let ran: Bool?
            let reason: String?
        }
        let result = try await self.read(RunResult.self, "cron.run", ["id": .init(id), "mode": .init("force")])
        if result.enqueued == true { return String(localized: "Run queued.") }
        if result.ran == true { return String(localized: "Run started.") }
        if result.reason == "already-running" { return String(localized: "This automation is already running.") }
        throw AutomationFormError.notStarted
    }
}

enum AutomationFormError: LocalizedError {
    case noRevision, changed, invalid, removed, pastDate, notStarted
    var errorDescription: String? {
        switch self {
        case .notStarted: String(localized: "Run didn’t start.")
        case .noRevision: String(localized: "Refresh this automation before making changes.")
        case .changed: String(localized: "The list changed. Try again to reload it.")
        case .removed: String(localized: "This automation changed or was deleted. Refresh to check.")
        case .pastDate: String(localized: "Choose a future date and time.")
        case .invalid: String(localized: "Check the name, instructions, and schedule.")
        }
    }
}
