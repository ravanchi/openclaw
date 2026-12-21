import OpenClawChatUI
import OpenClawProtocol
import SwiftUI

struct AgentRowAvatar: View {
    @Environment(NodeAppModel.self) private var appModel
    let agentID: String?
    let size: CGFloat

    var body: some View {
        if let agentID, let agent = self.appModel.displayAgents.first(where: { $0.id == agentID }) {
            AgentAvatarBadge(agent: agent, size: self.size, prominent: true)
        } else {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .frame(width: self.size, height: self.size)
                .foregroundStyle(OpenClawBrand.textTertiary)
                .accessibilityHidden(true)
        }
    }
}

/// An agent's portrait, or its emoji or initials once the app knows it has none.
struct AgentAvatarBadge: View {
    @Environment(NodeAppModel.self) private var appModel
    let agent: AgentSummary
    let size: CGFloat
    var prominent = false

    var body: some View {
        AgentAvatarArtwork(
            agent: self.agent,
            portrait: self.appModel.agentAvatarImage(for: self.agent.id),
            knowsAvatar: self.appModel.knowsAgentAvatar(for: self.agent.id),
            size: self.size,
            prominent: self.prominent)
            .accessibilityHidden(true)
    }
}

/// The badge's drawing from already-resolved state, so a raster of it still follows the model.
private struct AgentAvatarArtwork: View {
    let agent: AgentSummary?
    var fallbackName = ""
    var fallbackBadge: String?
    let portrait: UIImage?
    let knowsAvatar: Bool
    let size: CGFloat
    var prominent = false

    var body: some View {
        ZStack {
            if let portrait = self.portrait {
                Image(uiImage: portrait)
                    .resizable()
                    .scaledToFill()
            } else {
                Circle()
                    .fill(self.prominent ? OpenClawBrand.textStrong : OpenClawSidebarPalette.elevated)
                    .overlay(Circle().strokeBorder(OpenClawSidebarPalette.hairline, lineWidth: 1))
                // Initials only once the portrait is known to be missing, so they never flash before it.
                if self.knowsAvatar {
                    Text(verbatim: self.fallbackBadge ?? AgentIdentityPresentation.badge(
                        avatarText: self.agent?.identity?["emoji"]?.value as? String,
                        displayName: self.agent.map(AgentIdentityPresentation.displayName(for:)) ?? self.fallbackName))
                        .font(self.prominent && self.size > 24 ? OpenClawType.headlineBold : OpenClawType.caption2Bold)
                        .foregroundStyle(self.prominent ? OpenClawBrand.canvas : OpenClawSidebarPalette.textStrong)
                        .minimumScaleFactor(0.65)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: self.size, height: self.size)
        .clipShape(Circle())
    }
}

/// One agent row of a native agent menu: its name with its avatar. Menus draw only images, so the
/// avatar is rendered to one. The portrait is read here, where a change redraws the row, not inside
/// the renderer. The caller sets the name's font.
struct AgentMenuLabel: View {
    @Environment(NodeAppModel.self) private var appModel
    let agent: AgentSummary

    var body: some View {
        let artwork = AgentAvatarArtwork(
            agent: self.agent,
            portrait: self.appModel.agentAvatarImage(for: self.agent.id),
            knowsAvatar: self.appModel.knowsAgentAvatar(for: self.agent.id),
            size: 24)
        RenderedAgentLabel(name: AgentIdentityPresentation.displayName(for: self.agent), artwork: artwork)
    }
}

struct ActiveAgentTabIcon: View {
    @Environment(NodeAppModel.self) private var appModel
    let selected: Bool

    var body: some View {
        let chat = self.appModel.chatPresentation
        let pinned = chat.viewModel?.isAttachmentOwnerPinned == true
        let id = self.appModel.chatAgentId
        let name = pinned ? chat.presentationAgentName : self.appModel.chatAgentName
        let artwork = AgentAvatarArtwork(
            agent: self.appModel.displayAgents.first { $0.id == id },
            fallbackName: name,
            fallbackBadge: pinned ? chat.presentationAgentBadge : nil,
            portrait: pinned ? chat.presentationAgentAvatar : self.appModel.agentAvatarImage(for: id),
            knowsAvatar: true,
            size: 24,
            prominent: self.selected)
        artwork
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: name))
    }
}

private struct RenderedAgentLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let name: String
    let artwork: AgentAvatarArtwork

    var body: some View {
        Label {
            Text(verbatim: self.name)
        } icon: {
            self.rendered(self.artwork).renderingMode(.original)
        }
    }

    private func rendered(_ artwork: AgentAvatarArtwork) -> Image {
        let renderer = ImageRenderer(content: artwork
            .environment(\.colorScheme, self.colorScheme)
            .environment(\.dynamicTypeSize, self.dynamicTypeSize))
        renderer.scale = self.displayScale
        guard let image = renderer.uiImage else {
            return Image(systemName: "person.crop.circle")
        }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
    }
}
