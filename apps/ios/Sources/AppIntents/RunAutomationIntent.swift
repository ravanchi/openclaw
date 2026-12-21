import AppIntents
import Foundation

struct RunAutomationIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Automation"
    static let description: IntentDescription? = IntentDescription(
        "Run an existing OpenClaw automation now without changing its schedule.")
    static let supportedModes: IntentModes = .background
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Automation", requestValueDialog: "Which automation would you like to run?")
    var automation: ShortcutAutomation

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$automation)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let connection = try await AutomationShortcutConnection.connect()
        guard self.automation.owner == connection.owner else { throw AutomationShortcutError.unavailable }
        let feedback = try await connection.gateway.runNow(id: self.automation.jobID)
        return .result(value: feedback, dialog: "\(feedback)")
    }
}

struct ShortcutAutomation: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Automation"
    static let defaultQuery = ShortcutAutomationQuery()

    let owner: String
    let jobID: String
    let name: String
    let agentName: String
    let avatar: Data?
    let enabled: Bool

    static func identifier(owner: String, jobID: String) -> String {
        "\(owner).\(jobID)"
    }

    var id: String {
        Self.identifier(owner: self.owner, jobID: self.jobID)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(self.name)",
            subtitle: self.enabled ? "\(self.agentName)" : "\(self.agentName) · Paused",
            image: self.avatar
                .map { .init(data: $0, isTemplate: false) } ?? .init(systemName: "clock.arrow.circlepath"))
    }
}

struct ShortcutAutomationQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [ShortcutAutomation] {
        try await AutomationShortcutConnection.connect().automations()
    }

    func entities(matching string: String) async throws -> [ShortcutAutomation] {
        let search = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await self.suggestedEntities().filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
                $0.agentName.localizedCaseInsensitiveContains(search)
        }
    }

    func entities(for identifiers: [String]) async throws -> [ShortcutAutomation] {
        guard !identifiers.isEmpty else { return [] }
        let jobs = try await AutomationShortcutConnection.connect().automations(ids: Set(identifiers))
        return try identifiers.map { id in
            guard let job = jobs.first(where: { $0.id == id }) else { throw AutomationShortcutError.unavailable }
            return job
        }
    }
}

@MainActor
private struct AutomationShortcutConnection {
    let app: NodeAppModel
    let gateway: AutomationGateway
    let owner: String

    static func connect() async throws -> Self {
        guard let app = OpenClawAppModelRegistry.appModel,
              let id = GatewaySettingsStore.activeGatewayEntry()?.stableID,
              GatewayStableIdentifier.matches(app.chatTranscriptCacheGatewayID, id),
              let owner = GatewayStableIdentifier.storageComponent(id)
        else { throw ShortcutChatRun.SendError.needsConnection }
        app.prepareShortcutChatConnection(gatewayID: id)
        let deadline = ContinuousClock.now + .seconds(4)
        while !app.isOperatorGatewayConnected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(150))
        }
        guard let gateway = await AutomationGateway.connected(app, gatewayID: id),
              GatewayStableIdentifier.matches(GatewaySettingsStore.activeGatewayEntry()?.stableID, id),
              GatewayStableIdentifier.matches(app.chatTranscriptCacheGatewayID, id)
        else { throw ShortcutChatRun.SendError.needsConnection }
        try Task.checkCancellation()
        guard gateway.canManage else { throw AutomationShortcutError.needsAdmin }
        return Self(app: app, gateway: gateway, owner: owner)
    }

    func automations(ids: Set<String>? = nil) async throws -> [ShortcutAutomation] {
        var jobs: [ShortcutAutomation] = []
        var offset = 0
        var revision: String?
        var avatars: [String: Data] = [:]
        while true {
            try Task.checkCancellation()
            let page = try await self.gateway.listPage(offset: offset, revision: revision)
            guard let active = GatewaySettingsStore.activeGatewayEntry()?.stableID,
                  GatewayStableIdentifier.storageComponent(active) == self.owner,
                  GatewayStableIdentifier.matches(self.app.chatTranscriptCacheGatewayID, active),
                  self.app.hasOperatorAdminScope else { throw AutomationShortcutError.unavailable }
            for job in page.jobs {
                guard ids?.contains(ShortcutAutomation.identifier(owner: self.owner, jobID: job.id)) != false
                else { continue }
                let agentID = job.effectiveAgentId ?? job.agentId ?? self.app.gatewayDefaultAgentId ?? "main"
                if avatars[agentID] == nil, let image = self.app.agentAvatarImage(for: agentID) {
                    avatars[agentID] = NodeAppModel.shareAvatarData(image)
                }
                jobs.append(ShortcutAutomation(
                    owner: self.owner,
                    jobID: job.id,
                    name: job.displayName ?? job.name,
                    agentName: self.app.chatAgentDisplayName(for: agentID),
                    avatar: avatars[agentID],
                    enabled: job.enabled))
            }
            if let ids, jobs.count == ids.count { return jobs }
            guard page.hasMore, let next = page.nextOffset else { return jobs }
            offset = next
            revision = page.snapshotRevision
        }
    }
}

enum AutomationShortcutError: LocalizedError {
    case needsAdmin, unavailable

    var errorDescription: String? {
        switch self {
        case .needsAdmin: String(localized: "Running automations requires Gateway administrator access.")
        case .unavailable:
            String(localized: "Automation unavailable. Check your Gateway or choose another automation in Shortcuts.")
        }
    }
}
