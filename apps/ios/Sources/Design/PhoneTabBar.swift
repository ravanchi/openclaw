import SwiftUI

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
    private(set) var moreOrder: String

    init(storage: String, desktopAvailable: Bool, moreOrder: String = "") {
        self.desktopAvailable = desktopAvailable
        self.saved = Array(RootTabs.sidebarPages(from: storage).prefix(Self.capacity))
        self.moreOrder = moreOrder
    }

    var storage: String {
        self.saved.map(\.rawValue).joined(separator: ",")
    }

    var pages: [Page] {
        self.saved.filter { $0 != .desktop || self.desktopAvailable }
    }

    private var orderedPages: [Page] {
        let order = RootTabs.sidebarPages(from: self.moreOrder)
        return order + RootTabs.pinnableSidebarPages.filter { !order.contains($0) }
    }

    var gridPages: [Page] {
        self.orderedPages.filter {
            $0 != .sessions && ($0 != .desktop || self.desktopAvailable) && !self.saved.contains($0)
        }
    }

    mutating func reorderGrid(_ page: Page, in order: [Page]) {
        guard let index = order.firstIndex(of: page) else { return }
        var updated = self.orderedPages.filter { $0 != page }
        let next = order.dropFirst(index + 1).first
        let destination = next.flatMap { updated.firstIndex(of: $0) } ?? updated.endIndex
        updated.insert(page, at: destination)
        self.moreOrder = updated.map(\.rawValue).joined(separator: ",")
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

@MainActor
@Observable
final class PhoneTabEditor {
    typealias Page = RootTabs.SidebarDestination

    var editing = false
    private(set) var page: Page?
    private(set) var location = CGPoint.zero
    private(set) var order: [Page]?
    private(set) var settling = false
    private var proposal: PhoneTabLayout?
    var proposedTabs: [PhoneTab]? {
        self.proposal?.tabs
    }

    @ObservationIgnored var barFrame = CGRect.zero
    @ObservationIgnored var gridVisible = false
    @ObservationIgnored var frames: [Page: CGRect] = [:]
    @ObservationIgnored private var slots: [CGRect] = []
    @ObservationIgnored private var original: [Page] = []

    func move(_ drag: DragGesture.Value, pages: [Page], layout: PhoneTabLayout, rtl: Bool) {
        if self.settling { self.cancel() }
        if self.page == nil {
            guard let source = pages.first(where: { self.frames[$0]?.contains(drag.startLocation) == true }) else {
                return
            }
            self.begin(source, pages: pages)
        }
        guard let page = self.page else { return }
        self.location = drag.location
        let target = self.dropTarget(at: drag.location, layout: layout, rtl: rtl)
        var candidate = layout
        if let target, candidate.place(page, on: target) {
            if self.proposal?.pages != candidate.pages { self.proposal = candidate }
            self.order = nil
            return
        }
        if self.proposal != nil { self.proposal = nil }
        if let order = self.gridOrder(page, at: drag.location), self.order != order {
            self.order = order
        }
    }

    private func begin(_ page: Page, pages: [Page]) {
        self.page = page
        self.original = pages
        self.slots = pages.map { self.frames[$0] ?? .zero }
    }

    func displayedPages(_ pages: [Page]) -> [Page] {
        guard let page else { return pages }
        if self.proposal != nil { return pages.filter { $0 != page } }
        return self.order ?? self.original
    }

    private func gridOrder(_ page: Page, at point: CGPoint) -> [Page]? {
        guard let index = self.slots.firstIndex(where: { !$0.isEmpty && $0.insetBy(dx: -6, dy: -14).contains(point) })
        else { return nil }
        var order = self.original.filter { $0 != page }
        order.insert(page, at: index)
        return order
    }

    func previewReturn(_ page: Page, at point: CGPoint, layout: PhoneTabLayout) {
        guard self.gridVisible else { return }
        if self.settling { self.cancel() }
        if self.page == nil {
            self.frames[page] = nil
            self.begin(page, pages: layout.gridPages + [page])
        }
        guard self.page == page else { return }
        if let trailing = self.frames[self.order?.last ?? page] {
            self.slots[self.slots.count - 1] = trailing
        }
        let order = self.gridOrder(page, at: point)
        if self.order != order { self.order = order }
    }

    private func dropTarget(at point: CGPoint, layout: PhoneTabLayout, rtl: Bool) -> PhoneTab? {
        guard self.barFrame.width > 0, self.barFrame.insetBy(dx: -24, dy: -24).contains(point) else { return nil }
        let x = (rtl ? self.barFrame.maxX - point.x : point.x - self.barFrame.minX) / self.barFrame.width
        if layout.hasSpace { return x < 0.5 ? .chat : .more }
        let tabs = layout.tabs
        let index = Int(x * CGFloat(tabs.count))
        guard tabs.indices.contains(index), tabs[index].isCustom else { return nil }
        return tabs[index]
    }

    func finish(layout: Binding<PhoneTabLayout>, reduceMotion: Bool) {
        guard let page else { return }
        self.editing = true
        if let proposal {
            layout.wrappedValue = proposal
        } else if let order, order != self.original {
            layout.wrappedValue.reorderGrid(page, in: order)
        }
        guard !reduceMotion else {
            self.cancel()
            return
        }
        withAnimation(.spring(duration: 0.3, bounce: 0.1)) {
            self.settling = true
            if self.proposal == nil, let index = (self.order ?? self.original).firstIndex(of: page) {
                let slot = self.slots[index]
                self.location = CGPoint(x: slot.midX, y: slot.minY + 34)
            }
        } completion: {
            guard self.settling, self.page == page else { return }
            withAnimation(.easeOut(duration: 0.12)) { self.cancel() }
        }
    }

    func endEditing() {
        self.cancel()
        self.editing = false
    }

    func cancel() {
        self.settling = false
        self.page = nil
        self.order = nil
        self.proposal = nil
    }
}

struct PhoneTabBar: View {
    static let height: CGFloat = 50
    static let contentInset = Self.height + 8
    private static let removalDistance: CGFloat = 68

    @Binding var layout: PhoneTabLayout
    let editor: PhoneTabEditor
    private var tabs: [PhoneTab] {
        self.layout.tabs
    }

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
    @State private var pulledTab: PhoneTab?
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

    private var reordering: Bool {
        self.editor.editing || self.editor.page != nil || self.pulledTab != nil
    }

    var body: some View {
        GeometryReader { proxy in
            let baseTabs = self.editor.proposedTabs ?? self.tabs
            let count = CGFloat(baseTabs.count)
            let width = min(78, max(0, proxy.size.width - 32) / count)
            let size = width * count
            let frame = proxy.frame(in: .global)
            let swap = self.reorderedLayout(at: self.touch?.location, width: width, frame: frame, size: size)
            let tabs = swap?.tabs ?? baseTabs
            let index = tabs.firstIndex(of: self.highlightedTab) ?? 0
            let center = (CGFloat(index) + 0.5) * width
            let touchX = self.pulledTab == nil ? self.touch.map {
                self.tabX($0.location, midX: frame.midX, size: size)
            } : nil
            let position = self.preview != nil ? center : min(max(touchX ?? center, width / 2), size - width / 2)
            let lifted = self.touch != nil && !self.reordering && !self.reduceMotion && !self.reduceTransparency
            let animation: Animation? = self.reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.16)
            ZStack(alignment: .bottom) {
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { tab in
                        self.button(tab)
                            .frame(width: width)
                            .transition(.scale(scale: 0.68).combined(with: .opacity))
                    }
                }
                .frame(width: size, height: Self.height)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { self.editor.barFrame = $0 }
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isTabBar)
                .accessibilityIdentifier("RootTabs.PhoneBar")
                .background {
                    Capsule()
                        .fill(lifted || self.reordering ? Color.clear : Color.primary.opacity(0.10))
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
                .animation(animation, value: tabs)
                .sensoryFeedback(.selection, trigger: self.tabs)
                .sensoryFeedback(.selection, trigger: swap != nil) { _, swapping in swapping }
                .task(id: self.touch != nil) {
                    guard self.touch != nil else {
                        if self.pulledTab != nil { self.editor.cancel() }
                        self.pulledTab = nil
                        if !self.showsAgents { self.preview = nil }
                        return
                    }
                    guard !self.editor.editing else { return }
                    try? await Task.sleep(for: .milliseconds(280))
                    guard !Task.isCancelled, self.pulledTab == nil, let touch = self.touch else { return }
                    let tab = self.tab(at: touch.location, width: width, frame: frame, size: size)
                    if let tab, tab.isCustom, self.layout.pages.count > 1,
                       hypot(touch.translation.width, touch.translation.height) < 12,
                       tab == self.tab(at: touch.startLocation, width: width, frame: frame, size: size)
                    {
                        self.pulledTab = tab
                    } else {
                        self.preview = tab
                    }
                }
                self.floatingIcon(frame: frame, tabs: tabs, width: width)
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
            .animation(animation, value: self.pulledTab)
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

    private func reorderedLayout(at point: CGPoint?, width: CGFloat, frame: CGRect, size: CGFloat) -> PhoneTabLayout? {
        guard let point, case let .page(page) = self.pulledTab,
              let target = self.tab(at: point, width: width, frame: frame, size: size),
              target.isCustom, target != self.pulledTab else { return nil }
        var layout = self.layout
        return layout.place(page, on: target) ? layout : nil
    }

    private func slide(width: CGFloat, frame: CGRect, size: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating(self.$touch) { value, touch, _ in touch = value }
            .onChanged { value in
                if let pulledTab {
                    if self.selection == .more, case let .page(page) = pulledTab {
                        if value.translation.height <= -Self.removalDistance {
                            self.editor.previewReturn(page, at: value.location, layout: self.layout)
                        } else if self.editor.page == page {
                            self.editor.cancel()
                        }
                    }
                    return
                }
                let pullingUp = -value.translation.height > max(14, abs(value.translation.width))
                let movingInEditor = self.editor.editing && abs(value.translation.width) > 5
                if pullingUp || movingInEditor,
                   let start = self.tab(at: value.startLocation, width: width, frame: frame, size: size),
                   start.isCustom, self.preview == nil || self.preview == start
                {
                    self.preview = nil
                    self.pulledTab = start
                    return
                }
                if self.preview != nil, let tab = self.tab(at: value.location, width: width, frame: frame, size: size) {
                    self.preview = tab
                }
            }
            .onEnded { value in
                if let pulledTab {
                    if value.translation.height <= -Self.removalDistance {
                        self.remove(pulledTab, at: value.location)
                    } else if let swap = self.reorderedLayout(
                        at: value.location,
                        width: width,
                        frame: frame,
                        size: size)
                    {
                        self.layout = swap
                    }
                    self.editor.cancel()
                    self.pulledTab = nil
                    return
                }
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

    private func remove(_ tab: PhoneTab, at point: CGPoint? = nil) {
        guard tab.isCustom, case let .page(page) = tab else { return }
        var layout = self.layout
        if self.selection == .more, let point {
            self.editor.previewReturn(page, at: point, layout: layout)
            if let order = self.editor.order { layout.reorderGrid(page, in: order) }
        }
        if self.selection == tab { self.selection = .more }
        layout.remove(page)
        self.layout = layout
    }

    @ViewBuilder
    private func floatingIcon(frame: CGRect, tabs: [PhoneTab], width: CGFloat) -> some View {
        let spring: Animation? = self.reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.14)
        if let page = self.editor.page, self.pulledTab == nil {
            let slot = self.editor.proposedTabs?.firstIndex(of: .page(page))
            let point = self.editor.location
            let offset = (CGFloat(slot ?? 0) + 0.5 - CGFloat(tabs.count) / 2) * width
            let x = frame.width / 2 + offset * (self.direction == .rightToLeft ? -1 : 1)
            let lift: CGFloat = self.editor.settling ? 0 : (slot == nil ? 20 : 32)
            self.liftedPage(page, compact: slot != nil, ready: false)
                .position(
                    x: slot != nil ? x : point.x - frame.minX,
                    y: (slot != nil ? frame.height - Self.height / 2 : point.y - frame.minY) - lift)
                .animation(spring, value: slot)
                .transition(.opacity)
        } else if let pulledTab, case let .page(page) = pulledTab, let touch {
            let distance = max(0, -touch.translation.height)
            let ready = distance >= Self.removalDistance
            let lift = min(24, 12 + distance / 3)
            self.liftedPage(page, compact: !ready, ready: ready && self.editor.order == nil)
                .position(
                    x: touch.location.x - frame.minX,
                    y: touch.location.y - frame.minY - lift)
                .animation(spring, value: ready)
                .transition(self.reduceMotion ? .opacity : .asymmetric(
                    insertion: .offset(y: lift).combined(with: .opacity),
                    removal: ready ? .scale(scale: 0.55).combined(with: .opacity) :
                        .offset(y: distance + lift).combined(with: .opacity)))
        }
    }

    private func liftedPage(_ page: PhoneTabLayout.Page, compact: Bool, ready: Bool) -> some View {
        Image(systemName: page.phoneTabIcon)
            .font(.system(size: compact ? 21 : 28, weight: .medium))
            .foregroundStyle(OpenClawBrand.textStrong)
            .frame(width: 68, height: compact ? 44 : 68)
            .background(OpenClawBrand.canvas.opacity(0.82), in: .rect(cornerRadius: compact ? 22 : 19))
            .glassEffect(.regular, in: .rect(cornerRadius: compact ? 22 : 19))
            .shadow(color: .black.opacity(self.editor.settling ? 0.03 : 0.16), radius: compact ? 9 : 14, y: 4)
            .overlay(alignment: .topTrailing) {
                if ready {
                    Image(systemName: "minus.circle.fill")
                        .font(OpenClawType.title3)
                        .foregroundStyle(.white, OpenClawBrand.danger)
                        .offset(x: 4, y: -4)
                }
            }
            .sensoryFeedback(.selection, trigger: ready) { _, armed in armed }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func activate(_ tab: PhoneTab, isTap: Bool) {
        if self.editor.editing {
            guard isTap else { return }
            self.editor.endEditing()
        }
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
        if self.app.chatPresentation.viewModel?.isNewChatDraft == true {
            guard self.app.switchDraftAgent(to: id) else { return }
        } else {
            self.app.openAgentChat(id)
        }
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

    private func button(_ tab: PhoneTab) -> some View {
        let selected = !self.reordering && tab == self.highlightedTab
        let receiving = self.editor.proposedTabs != nil && self.editor.page.map(PhoneTab.page) == tab
        let attention = tab == .home && self.homeNeedsAttention
        return Button {
            self.activate(tab, isTap: true)
        } label: {
            self.icon(tab)
                .labelStyle(.iconOnly)
                .font(OpenClawType.title3)
                .symbolVariant(selected ? .fill : .none)
                .opacity(self.pulledTab == tab || receiving ? 0.14 : (self.reordering && !tab.isCustom ? 0.52 : 1))
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.1), value: self.pulledTab == tab)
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
        .accessibilityAddTraits(tab == self.selection ? .isSelected : [])
        .accessibilityActions {
            if tab == .chat, self.canSwitch {
                Button("Switch agent") { self.preview = .chat }
            } else if tab.isCustom {
                if case let .page(page) = tab, let other = self.layout.pages.first(where: { $0 != page }) {
                    Button("Swap Tabs") { _ = self.layout.place(page, on: .page(other)) }
                }
                Button("Remove from Tab Bar") { self.remove(tab) }
            }
        }
        .accessibilityValue(attention ? Text("Needs attention") : Text(verbatim: ""))
    }
}
