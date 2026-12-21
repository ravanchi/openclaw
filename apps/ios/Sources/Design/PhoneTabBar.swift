import SwiftUI
import UniformTypeIdentifiers

struct PhoneTabDrag: Codable, Transferable {
    let page: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "ai.openclaw.phone-tab"))
            .visibility(.ownProcess)
    }
}

extension RootTabs.SidebarDestination {
    var phoneTabIcon: String {
        self == .workboard ? "list.bullet.rectangle" : self.systemImage
    }

    var phoneTabTitle: String {
        self == .sessions ? String(localized: "All Sessions") : self.sidebarTitle
    }
}

enum PhoneTab: Hashable {
    case home
    case page(RootTabs.SidebarDestination)
    case more

    static let chat = Self.page(.chat)

    var isCustom: Bool {
        if case .page = self { return self != .chat }
        return false
    }
}

@MainActor
struct PhoneTabLayout {
    typealias Page = RootTabs.SidebarDestination
    private static let capacity = 2
    private let desktopAvailable: Bool
    private var saved: [Page]

    init(storage: String, desktopAvailable: Bool) {
        self.desktopAvailable = desktopAvailable
        self.saved = Array(RootTabs.sidebarPages(from: storage).prefix(Self.capacity))
    }

    var storage: String {
        self.saved.map(\.rawValue).joined(separator: ",")
    }

    var pages: [Page] {
        self.saved.filter { $0 != .desktop || self.desktopAvailable }
    }

    var tabs: [PhoneTab] {
        [.home, .chat] + self.pages.map(PhoneTab.page) + [.more]
    }

    var hasSpace: Bool {
        self.pages.count < Self.capacity
    }

    mutating func remove(_ page: Page) {
        self.saved.removeAll { $0 == page }
    }

    mutating func place(_ page: Page, on target: PhoneTab = .more) -> Bool {
        guard RootTabs.pinnableSidebarPages.contains(page), page != .desktop || self.desktopAvailable else {
            return false
        }
        var pages = self.pages
        if let index = pages.firstIndex(where: { .page($0) == target }) {
            if let source = pages.firstIndex(of: page) {
                guard source != index else { return false }
                pages.swapAt(source, index)
            } else if self.hasSpace {
                pages.insert(page, at: index)
            } else {
                pages[index] = page
            }
        } else {
            guard self.hasSpace, !pages.contains(page) else { return false }
            pages.insert(page, at: target == .more ? pages.endIndex : 0)
        }
        self.saved = pages
        return true
    }
}

struct PhoneTabBar: View {
    static let height: CGFloat = 50
    static let contentInset = Self.height + 8

    @Binding var layout: PhoneTabLayout
    private var tabs: [PhoneTab] {
        self.layout.tabs
    }

    @State private var dropTarget: PhoneTab?
    @Binding var selection: PhoneTab
    let homeNeedsAttention: Bool
    let onChatRetap: () -> Void

    @Environment(NodeAppModel.self) private var app
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 50
    @ScaledMetric(relativeTo: .footnote) private var titleHeight: CGFloat = 30
    @GestureState private var touch: DragGesture.Value?
    @State private var preview: PhoneTab?
    @State private var listFrame = CGRect.zero

    private var canSwitch: Bool {
        self.app.displayAgents.count > 1 && self.app.chatPresentation.viewModel?.isAttachmentOwnerPinned != true
    }

    private var showsAgents: Bool {
        self.preview == .chat && self.canSwitch
    }

    private var highlightedTab: PhoneTab {
        self.preview ?? self.selection
    }

    var body: some View {
        GeometryReader { proxy in
            let tabs = self.tabs
            let hasSpace = self.layout.hasSpace
            let width = min(78, max(0, proxy.size.width - 32) / CGFloat(max(1, tabs.count)))
            let size = width * CGFloat(tabs.count)
            let frame = proxy.frame(in: .global)
            let index = tabs.firstIndex(of: self.highlightedTab) ?? 0
            let center = (CGFloat(index) + 0.5) * width
            let touchX = self.touch.map { self.tabX($0.location, midX: frame.midX, size: size) }
            let position = self.preview != nil ? center : min(max(touchX ?? center, width / 2), size - width / 2)
            let lifted = self.touch != nil && !self.reduceMotion && !self.reduceTransparency
            let animation: Animation? = self.reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.16)
            ZStack(alignment: .bottom) {
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { tab in
                        self.tabButton(tab, hasSpace: hasSpace)
                    }
                }
                .frame(width: size, height: Self.height)
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isTabBar)
                .accessibilityIdentifier("RootTabs.PhoneBar")
                .background {
                    Capsule()
                        .fill(lifted ? Color.clear : Color.primary.opacity(0.10))
                        .frame(width: width * (lifted ? 0.96 : 0.86), height: lifted ? 48 : 40)
                        .glassEffect(lifted ? .clear.interactive() : .identity, in: .capsule)
                        .position(x: position, y: Self.height / 2)
                        .animation(animation, value: index)
                        .animation(animation, value: lifted)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .highPriorityGesture(self.slide(width: width, frame: frame, size: size))
                .glassEffect(.regular, in: .capsule)
                .overlay {
                    if self.dropTarget != nil, hasSpace {
                        Capsule().strokeBorder(OpenClawBrand.accent, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .animation(animation, value: tabs)
                .sensoryFeedback(.selection, trigger: tabs)
                .task(id: self.touch != nil) {
                    guard self.touch != nil else {
                        if !self.showsAgents { self.preview = nil }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled, let touch = self.touch else { return }
                    self.preview = self.tab(at: touch.location, width: width, frame: frame, size: size)
                }
                if self.showsAgents {
                    Color.clear
                        .contentShape(Rectangle())
                        .ignoresSafeArea()
                        .onTapGesture { self.preview = nil }
                        .accessibilityHidden(true)
                    let inset = Self.height + self.titleHeight + 12
                    self.agentMenu(maxHeight: proxy.size.height - inset - 16)
                        .foregroundStyle(OpenClawBrand.textStrong)
                        .padding(.bottom, inset)
                        .transition(self.reduceMotion ? .opacity : .scale(scale: 0.92, anchor: .bottom)
                            .combined(with: .opacity))
                }
                if let preview = self.preview {
                    self.previewTitle(preview)
                        .font(OpenClawType.footnoteMedium)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .frame(height: self.titleHeight)
                        .glassEffect(.regular, in: .capsule)
                        .offset(x: (center - size / 2) * (self.direction == .rightToLeft ? -1 : 1))
                        .accessibilityHidden(true)
                        .foregroundStyle(OpenClawBrand.textStrong)
                        .padding(.bottom, Self.height + 6)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .animation(self.reduceMotion ? nil : .snappy(duration: 0.2), value: self.preview)
            .sensoryFeedback(.selection, trigger: self.preview) { _, tab in tab != nil }
            .onChange(of: self.canSwitch) { _, enabled in
                if !enabled { self.preview = nil }
            }
        }
    }

    private func tabX(_ point: CGPoint, midX: CGFloat, size: CGFloat) -> CGFloat {
        size / 2 + (self.direction == .rightToLeft ? midX - point.x : point.x - midX)
    }

    private func tab(at point: CGPoint, width: CGFloat, frame: CGRect, size: CGFloat) -> PhoneTab? {
        let tabs = self.tabs
        guard width > 0, !tabs.isEmpty, abs(point.y - (frame.maxY - Self.height / 2)) < Self.height else {
            return nil
        }
        let x = self.tabX(point, midX: frame.midX, size: size)
        return tabs[min(max(Int(x / width), 0), tabs.count - 1)]
    }

    private func slide(width: CGFloat, frame: CGRect, size: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating(self.$touch) { value, touch, _ in touch = value }
            .onChanged { value in
                if self.preview != nil, let tab = self.tab(at: value.location, width: width, frame: frame, size: size) {
                    self.preview = tab
                }
            }
            .onEnded { value in
                if self.showsAgents, let id = self.agentID(at: value.location) {
                    self.selectAgent(id)
                    return
                }
                let tab = self.tab(at: value.location, width: width, frame: frame, size: size)
                if self.showsAgents, tab == .chat { return }
                let isTap = self.preview == nil && hypot(value.translation.width, value.translation.height) < 10
                self.preview = nil
                if let tab { self.activate(tab, isTap: isTap) }
            }
    }

    private func activate(_ tab: PhoneTab, isTap: Bool) {
        if isTap, tab == .chat, self.selection == .chat {
            self.onChatRetap()
        } else {
            self.selection = tab
        }
    }

    private func agentID(at point: CGPoint) -> String? {
        guard self.listFrame.contains(point) else { return nil }
        let index = Int((point.y - self.listFrame.minY) / self.rowHeight)
        let agents = self.app.displayAgents
        return agents.indices.contains(index) ? agents[index].id : nil
    }

    private func selectAgent(_ id: String) {
        self.preview = nil
        self.app.openAgentChat(id)
        self.selection = .chat
    }

    private func agentMenu(maxHeight: CGFloat) -> some View {
        let agents = self.app.displayAgents
        let highlighted = self.touch.flatMap { self.agentID(at: $0.location) }
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(agents, id: \.id) { agent in
                    let current = agent.id == self.app.chatAgentId
                    Button {
                        self.selectAgent(agent.id)
                    } label: {
                        HStack(spacing: 10) {
                            AgentAvatarBadge(agent: agent, size: 28)
                            Text(verbatim: self.app.chatAgentDisplayName(for: agent.id))
                                .font(OpenClawType.subheadMedium)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                            if current {
                                Image(systemName: "checkmark")
                                    .font(OpenClawType.subheadBold)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 12)
                        .frame(height: self.rowHeight)
                        .contentShape(Rectangle())
                        .background(
                            highlighted == agent.id ? Color.primary.opacity(0.12) : .clear,
                            in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("PhoneBar.Agent.\(agent.id)")
                    .accessibilityAddTraits(current ? .isSelected : [])
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(CGFloat(agents.count) * self.rowHeight, max(0, maxHeight)))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { self.listFrame = $0 }
        .padding(5)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .frame(maxWidth: 264)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { self.preview = nil }
    }

    @ViewBuilder
    private func previewTitle(_ tab: PhoneTab) -> some View {
        if tab == .chat {
            if self.canSwitch {
                Text("Switch agent")
            } else {
                Text(verbatim: self.app.chatAgentDisplayName(for: self.app.chatAgentId))
            }
        } else {
            self.icon(tab).labelStyle(.titleOnly)
        }
    }

    @ViewBuilder
    private func icon(_ tab: PhoneTab) -> some View {
        switch tab {
        case .home:
            Label("Home", systemImage: "house")
        case .page(.chat):
            ActiveAgentTabIcon(selected: tab == self.highlightedTab)
        case let .page(destination):
            Label(destination.phoneTabTitle, systemImage: destination.phoneTabIcon)
        case .more:
            Label("More", systemImage: "circle.grid.2x2")
        }
    }

    @ViewBuilder
    private func tabButton(_ tab: PhoneTab, hasSpace: Bool) -> some View {
        if hasSpace || tab.isCustom {
            self.button(tab)
                .overlay {
                    if !hasSpace, self.dropTarget == tab {
                        Capsule().strokeBorder(OpenClawBrand.accent, lineWidth: 2)
                            .padding(4)
                            .allowsHitTesting(false)
                    }
                }
                .dropDestination(for: PhoneTabDrag.self) { items, _ in
                    guard items.count == 1, let item = items.first,
                          let page = RootTabs.SidebarDestination(rawValue: item.page) else { return false }
                    return self.layout.place(page, on: tab)
                } isTargeted: { targeted in
                    if targeted {
                        self.dropTarget = tab
                    } else if self.dropTarget == tab {
                        self.dropTarget = nil
                    }
                }
        } else {
            self.button(tab)
        }
    }

    private func button(_ tab: PhoneTab) -> some View {
        let selected = tab == self.highlightedTab
        let attention = tab == .home && self.homeNeedsAttention
        return Button {
            self.activate(tab, isTap: true)
        } label: {
            self.icon(tab)
                .labelStyle(.iconOnly)
                .font(OpenClawType.title3)
                .symbolVariant(selected ? .fill : .none)
                .foregroundStyle(selected ? OpenClawBrand.accent : OpenClawBrand.textStrong.opacity(0.8))
                .overlay(alignment: .topTrailing) {
                    if attention {
                        Text(verbatim: "!")
                            .font(OpenClawType.caption2Bold)
                            .foregroundStyle(.white)
                            .frame(width: 15, height: 15)
                            .background(OpenClawBrand.accentFill, in: Circle())
                            .offset(x: 9, y: -6)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityActions {
            if tab == .chat, self.canSwitch {
                Button("Switch agent") { self.preview = .chat }
            }
        }
        .accessibilityValue(attention ? Text("Needs attention") : Text(verbatim: ""))
    }
}
