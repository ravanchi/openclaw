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
                    let badge = self.fallbackBadge ?? AgentIdentityPresentation.badge(
                        avatarText: self.agent?.identity?["emoji"]?.value as? String,
                        displayName: self.agent.map(AgentIdentityPresentation.displayName(for:)) ?? self.fallbackName)
                    let headline = self.prominent && self.size > (badge.count > 1 ? 28 : 24)
                    Text(verbatim: badge)
                        .font(self.size >= 60
                            ? OpenClawType.avatar(size: self.size * 0.36)
                            : (headline ? OpenClawType.headlineBold : OpenClawType.caption2Bold))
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

struct DraftAgentCarousel<Label: View>: View {
    @Environment(NodeAppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var centeredID: String?
    let agents: [AgentSummary]
    let selectedID: String
    let canSwitch: Bool
    let label: Label

    init(agents: [AgentSummary], selectedID: String, canSwitch: Bool, @ViewBuilder label: () -> Label) {
        self.agents = agents
        self.selectedID = selectedID
        self.canSwitch = canSwitch
        self.label = label()
        self._centeredID = State(initialValue: selectedID)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let step = min(200, width * 0.39)
            let reduceMotion = self.reduceMotion
            let diameter: CGFloat = height < 240 ? 60 : 88
            ZStack {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(self.agents, id: \.id) { agent in
                            AgentAvatarBadge(agent: agent, size: diameter, prominent: true)
                                .visualEffect { content, geometry in
                                    let x = geometry.frame(in: .scrollView(axis: .horizontal)).midX
                                    let distance = min(1, abs(x - width / 2) / max(1, step))
                                    return content
                                        .scaleEffect(reduceMotion ? 1 : 1 - 0.35 * distance)
                                        .opacity(1 - 0.65 * distance)
                                }
                                .offset(y: -36)
                                .frame(width: step, height: height)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.horizontal, (width - step) / 2)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.never)
                .scrollDisabled(!self.canSwitch)
                .scrollTargetBehavior(AgentSnap(step: step))
                .scrollPosition(id: self.$centeredID, anchor: .center)
                .onScrollPhaseChange { previous, phase in
                    guard phase == .idle, previous == .decelerating || previous == .interacting,
                          let id = self.centeredID, id != self.selectedID else { return }
                    if !self.app.switchDraftAgent(to: id) { self.centerSelected() }
                }
                .onChange(of: self.selectedID) { self.centerSelected() }
                .sensoryFeedback(.selection, trigger: self.selectedID)
                .accessibilityHidden(true)
                .contentShape(Rectangle())
                .onTapGesture {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }

                VStack(spacing: 10) {
                    self.label
                    self.indicators
                }
                .padding(.horizontal, OpenClawProMetric.pagePadding)
                .offset(y: diameter / 2 + 4)
            }
        }
    }

    private struct AgentSnap: ScrollTargetBehavior {
        let step: CGFloat

        func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
            guard self.step > 0, target.rect.width == context.containerSize.width else { return }
            let start = (context.originalTarget.rect.minX / self.step).rounded()
            let proposed = (target.rect.minX / self.step).rounded()
            let index = min(start + 1, max(start - 1, proposed))
            target.rect.origin.x = index * self.step
        }
    }

    private func centerSelected() {
        withAnimation(self.reduceMotion ? nil : .snappy(duration: 0.32)) {
            self.centeredID = self.selectedID
        }
    }

    private var indicators: some View {
        let index = self.agents.firstIndex { $0.id == self.selectedID } ?? 0
        let count = min(7, self.agents.count)
        let start = min(max(0, index - count / 2), self.agents.count - count)
        return HStack(spacing: 6) {
            ForEach(start..<(start + count), id: \.self) { position in
                Circle()
                    .fill(.primary.opacity(position == index ? 0.8 : 0.18))
                    .frame(width: 6, height: 6)
            }
        }
        .accessibilityHidden(true)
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
            size: 28,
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
