import AppIntents
import Foundation
import OpenClawChatUI

struct ShortcutAgent: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent"
    static let defaultQuery = ShortcutAgentQuery()

    let id: String
    let agentID: String
    let name: String
    let avatar: Data?
    let sessionKey: String

    static func spokenName(_ name: String) -> String {
        name.split { $0 == "." || $0.isWhitespace }.joined(separator: " ")
    }

    var displayRepresentation: DisplayRepresentation {
        let spoken = Self.spokenName(self.name)
        return DisplayRepresentation(
            title: "\(self.name)",
            subtitle: self.name == self.agentID ? nil : "\(self.agentID)",
            image: self.avatar.map { .init(data: $0, isTemplate: false) } ?? .init(systemName: "person.crop.circle"),
            synonyms: spoken.isEmpty || spoken == self.name ? [] : ["\(spoken)"])
    }
}

struct ShortcutAgentQuery: EntityStringQuery {
    func suggestedEntities() async throws -> [ShortcutAgent] {
        await Self.agents()
    }

    func entities(matching string: String) async throws -> [ShortcutAgent] {
        let search = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = ShortcutAgent.spokenName(search)
        return await Self.agents().filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) ||
                $0.agentID.localizedCaseInsensitiveContains(search) ||
                (!spoken.isEmpty && ShortcutAgent.spokenName($0.name).localizedCaseInsensitiveContains(spoken))
        }
    }

    func entities(for identifiers: [String]) async throws -> [ShortcutAgent] {
        let agents = await Self.agents(ids: Set(identifiers))
        return try identifiers.map { id in
            guard let agent = agents.first(where: { $0.id == id }) else {
                throw ShortcutChatRun.SendError.agentUnavailable
            }
            return agent
        }
    }

    @MainActor
    static func agents(ids: Set<String>? = nil, gatewayID: String? = nil) async -> [ShortcutAgent] {
        guard let model = OpenClawAppModelRegistry.appModel else { return [] }
        await model.restoreChatSessionRoutingIdentityIfNeeded()
        guard let active = GatewaySettingsStore.activeGatewayEntry(),
              GatewayStableIdentifier.matches(model.chatTranscriptCacheGatewayID, active.stableID),
              gatewayID == nil || GatewayStableIdentifier.matches(gatewayID, active.stableID),
              let owner = GatewayStableIdentifier.storageComponent(active.stableID),
              let routing = OpenClawChatSessionRoutingIdentity(contract: model.chatSessionRoutingContract),
              routing.scope == "per-sender"
        else { return [] }
        return model.displayAgents.compactMap { agent in
            let id = "\(owner).\(agent.id)"
            guard ids?.contains(id) != false else { return nil }
            return ShortcutAgent(
                id: id,
                agentID: agent.id,
                name: model.chatAgentDisplayName(for: agent.id),
                avatar: model.agentAvatarImage(for: agent.id).flatMap { NodeAppModel.shareAvatarData($0) },
                sessionKey: SessionKey.makeAgentSessionKey(agentId: agent.id, baseKey: routing.mainSessionKey))
        }
    }
}
