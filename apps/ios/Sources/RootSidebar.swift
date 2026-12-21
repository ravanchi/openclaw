import OpenClawChatUI
import OpenClawProtocol
import SwiftUI

struct RootSidebar: View {
    @Environment(NodeAppModel.self) private var appModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: RootSidebarModel
    @State private var statusFilter = SessionStatusFilter()
    @State private var scrollAnchor = RootSidebarScrollAnchor()
    @State private var scrollPosition = ScrollPosition()
    @State private var sessionLimit = RootSidebar.recentSessionCap
    @State private var pullToSearch = RootSidebarPullTracker()
    @State private var shownChildren: [String: Int] = [:]
    @State private var presentedAttention: OpenClawChatAttentionPresentation?
    @State private var hasShownStartupSkeleton = false
    @AppStorage("sidebar.pinnedSessionsCollapsed") private var pinnedSessionsCollapsed = false
    @AppStorage("sidebar.sessionsCollapsed") private var sessionsCollapsed = false
    @AppStorage(RootTabs.pinnedSidebarPagesStorageKey) private var pinnedPagesStorage: String = ""

    let selectedDestination: RootTabs.SidebarDestination
    let isSidebarVisible: Bool
    let selectDestination: (RootTabs.SidebarDestination) -> Void
    let selectSession: (OpenClawChatSessionEntry) -> Void
    let openPagesEditor: () -> Void
    let openSearch: () -> Void
    var drawerFooterBottomInset: CGFloat = 0
    var sessionsOnly = false

    var body: some View {
        let roster = self.model.allAgentSessions(for: self.appModel)
        let rows = self.statusFilter.scope == .archived
            ? self.statusFilter.archived : roster?.rows ?? self.model.sessions
        let filter = self.model.sidebarAgentFilter
        let sessions = filter.map { id in rows.filter { self.appModel.homeAgentID(for: $0) == id } } ?? rows
        let familyScope = SidebarFamilyExpansion.scope(
            gatewayID: self.appModel.chatTranscriptCacheGatewayID,
            profileID: self.appModel.sidebarProfileID ?? self.appModel.sidebarOwner?.profileID)
        let rowPass = SessionRowPass(
            selectedSessionKey: resolvedSelectedSessionKey,
            sessions: sessions,
            roster: roster,
            categories: self.appModel.sessionGroups.names(for: sessions),
            familyScope: familyScope,
            expandedParents: self.model.familyExpansion.parents(in: familyScope),
            approvals: self.appModel.pendingApprovalAttentionRequests)
        ScrollView {
            // Keep sections mounted when the keyboard pushes a row with a presented menu out of view.
            VStack(alignment: .leading, spacing: 16) {
                if !self.sessionsOnly {
                    self.pagesSection(approvals: rowPass.approvals)
                        .padding(.top, 2)
                }
                self.sessionArea(rowPass: rowPass)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .modifier(RootSidebarAnchoredContent(anchor: self.scrollAnchor))
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .scrollPosition(self.$scrollPosition)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 0 &&
                geometry.visibleRect.maxY >= geometry.contentSize.height - 160
        } action: { _, nearEnd in
            guard nearEnd, self.sessionsOnly, self.isSidebarVisible, !self.sessionsCollapsed,
                  self.sessionLimit < sessions.count else { return }
            self.sessionLimit += 20
        }
        .onChange(of: filter) { self.resetSessionList() }
        .onChange(of: self.statusFilter.scope) { self.resetSessionList() }
        .modifier(RootSidebarPullToSearchTracking(tracker: self.pullToSearch, openSearch: self.openSearch))
        .safeAreaBar(edge: .top, spacing: 0) {
            self.agentHeader
                .accessibilityHidden(!self.isSidebarVisible)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            // Search opens full screen over the sidebar, so the footer never rides up with the keyboard.
            if self.sessionsOnly {
                HStack {
                    self.newChatButton
                    Spacer(minLength: 0)
                    self.searchButton
                }
                .padding(.horizontal, OpenClawProMetric.pagePadding)
                .padding(.top, 6)
                .padding(.bottom, self.drawerFooterBottomInset + 8)
                .accessibilityHidden(!self.isSidebarVisible)
            } else {
                self.footer.padding(.bottom, self.drawerFooterBottomInset)
            }
        }
        .task(id: self.archiveScope) {
            guard self.archiveScope != nil else { return }
            await self.statusFilter.loadArchived(appModel: self.appModel, allAgents: true)
        }
        .task(id: self.appModel.chatViewModelIdentityID) {
            await self.appModel.sessionGroups.refresh(appModel: self.appModel)
        }
        .foregroundStyle(OpenClawSidebarPalette.text)
        .background(OpenClawSidebarPalette.background)
        .onChange(of: self.isSidebarVisible) { _, isVisible in
            if !isVisible {
                self.presentedAttention = nil
            }
        }
    }

    private func resetSessionList() {
        guard self.sessionsOnly else { return }
        self.sessionLimit = Self.recentSessionCap
        self.scrollPosition.scrollTo(edge: .top)
    }

    private var archiveScope: UInt64? {
        guard self.sessionsOnly, self.isSidebarVisible, self.statusFilter.scope == .archived,
              self.appModel.isOperatorGatewayConnected else { return nil }
        return self.appModel.operatorAuthorityGeneration
    }

    private var pinnedPages: [RootTabs.SidebarDestination] {
        RootTabs.pinnedSidebarPages(from: self.pinnedPagesStorage)
            .filter { $0 != .desktop || self.appModel.isDesktopObserveAvailable }
    }

    private var agentHeader: some View {
        HStack(spacing: 8) {
            if !self.appModel.displayAgents.isEmpty {
                RootSidebarAgentIdentity(selection: self.$model.sidebarAgentFilter)
            } else {
                Image("OpenClawHorizontal")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 112)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityLabel(Text(verbatim: "OpenClaw"))
            }
            Spacer(minLength: 0)
            if self.sessionsOnly {
                SessionStatusMenu(filter: self.statusFilter)
                    .accessibilityIdentifier("RootTabs.Sidebar.StatusScope")
            } else {
                self.searchButton
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var searchButton: some View {
        self.headerIconButton(
            systemName: "magnifyingglass",
            label: String(localized: "Search"),
            action: self.openSearch)
            .modifier(RootSidebarPullIndicator(tracker: self.pullToSearch))
            .accessibilityIdentifier("RootTabs.Sidebar.Search")
    }

    private var newChatButton: some View {
        Button {
            self.appModel.requestNewChat()
            self.selectSidebarDestination(.chat)
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    RootSidebarIcon(systemName: "plus")
                    Text(String(localized: "New Chat"))
                        .font(OpenClawType.subheadSemiBold)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .fixedSize(horizontal: true, vertical: false)

                RootSidebarIcon(systemName: "plus")
                    .frame(width: 44)
            }
            .frame(minHeight: 44)
            .foregroundStyle(.white)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(OpenClawSidebarPalette.accent).interactive(), in: Capsule())
        .disabled(!self.appModel.isOperatorGatewayConnected)
        .accessibilityLabel(String(localized: "New Chat"))
    }

    private func headerIconButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void) -> some View
    {
        Button(action: action) {
            RootSidebarIcon(systemName: systemName)
                .rootSidebarGlassCircle()
        }
        .buttonStyle(.plain)
        .foregroundStyle(OpenClawSidebarPalette.text)
        .accessibilityLabel(label)
    }

    private func sessionArea(rowPass: SessionRowPass) -> some View {
        let preparing = self.statusFilter.scope != .archived && rowPass.roster == nil &&
            (HomeSessions.Scope(self.appModel) != nil ||
                self.model.isPreparingDrawerSessions(appModel: self.appModel))
        let reserveRows = preparing || (self.hasShownStartupSkeleton && self.appModel.isOperatorGatewayConnected)
        return ZStack(alignment: .topLeading) {
            if reserveRows {
                // Keep the loading footprint under the incoming list. Longer lists still scroll
                // naturally; shorter ones don't pull the drawer up during the handoff.
                RootSidebarSessionSkeleton(
                    pinsCollapsed: self.pinnedSessionsCollapsed,
                    sessionsCollapsed: self.sessionsCollapsed)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(String(localized: "Loading sessions")))
                    .opacity(preparing ? 1 : 0)
                    .accessibilityHidden(!preparing)
                    .allowsHitTesting(false)
            }
            if !preparing {
                self.drawerSessionSections(rowPass: rowPass)
                    .transition(.opacity)
            }
        }
        .animation(self.reduceMotion || preparing ? nil : .easeOut(duration: 0.16), value: preparing)
        .onChange(of: preparing, initial: true) { _, loading in
            if loading { self.hasShownStartupSkeleton = true }
        }
    }

    private func drawerSessionSections(rowPass: SessionRowPass) -> some View {
        let active = self.statusFilter.scope == .active
        let sessionSections = active ? self.visibleSessionSections(rowPass) : []
        let sessionLayout = Self.sessionLayout(sessionSections)
        let actualSessionKeys = Set(rowPass.sessions.map(\.key))
        let sidebarSessionKeys = active ? Self.sessionKeys(in: sessionSections) : actualSessionKeys
        let collapsedParents = sidebarSessionKeys.subtracting(rowPass.expandedParents)
        let showsAllSessions = !self.sessionsOnly && sidebarSessionKeys.intersection(actualSessionKeys).count >= Self
            .recentSessionCap
        return VStack(alignment: .leading, spacing: 16) {
            if !sessionLayout.pinnedNodes.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    self.sessionSectionHeader(
                        String(localized: "Pinned"),
                        isCollapsed: self.$pinnedSessionsCollapsed,
                        id: "RootTabs.Sidebar.PinnedSection")
                    if !self.pinnedSessionsCollapsed {
                        let pinnedRows = SessionFamilyRows.rows(
                            sessionLayout.pinnedNodes, collapsed: collapsedParents, shownChildren: self.shownChildren)
                        ForEach(pinnedRows) { row in
                            self.sessionTreeRow(row, rowPass: rowPass)
                        }
                    }
                }
            }
            self.sessionsSection(
                sections: sessionLayout.sections,
                collapsedParents: collapsedParents,
                hasPinnedSessions: !sessionLayout.pinnedNodes.isEmpty,
                showsAllSessions: showsAllSessions,
                rowPass: rowPass)
        }
        .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.2), value: sessionLayout.pinnedNodes.map(\.id))
    }

    private var loadingSessionsRow: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(String(localized: "Loading sessions"))
                .font(OpenClawType.captionMedium)
                .foregroundStyle(OpenClawSidebarPalette.muted)
        }
        .frame(minHeight: 44)
        .padding(.horizontal, 10)
    }

    private func sessionsSection(
        sections: [ChatSessionSidebarModel.Section],
        collapsedParents: Set<String>,
        hasPinnedSessions: Bool,
        showsAllSessions: Bool,
        rowPass: SessionRowPass) -> some View
    {
        let pendingOwner = self.isSidebarVisible ? self.model.pendingRosterOwner(appModel: self.appModel) : nil
        let archived = self.statusFilter.scope == .archived
        let loading = archived ? self.statusFilter.isLoadingArchived : rowPass.roster == nil && self.model.isRefreshing
        let errorText = if archived {
            self.statusFilter.archiveLoadFailed ? String(localized: "Couldn’t load sessions") : self.statusFilter
                .partialLoadText
        } else if let roster = rowPass.roster {
            roster.partial ? String(localized: "Couldn’t load some sessions. Try again.") : nil
        } else {
            self.model.sessionErrorText
        }
        return VStack(alignment: .leading, spacing: 4) {
            if let failure = self.appModel.sessionGroups.failure {
                Text(verbatim: failure).font(OpenClawType.captionMedium).foregroundStyle(OpenClawBrand.warn)
            }
            if let sessionErrorText = errorText {
                // The notice says "Try again", so the sidebar offers it: the same reload as the Sessions screen.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: sessionErrorText)
                        .font(OpenClawType.captionMedium)
                        .foregroundStyle(OpenClawBrand.warn)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        Task { await self.refreshDrawer() }
                    } label: {
                        Text(String(localized: "Try again"))
                            .font(OpenClawType.captionSemiBold)
                            .foregroundStyle(OpenClawSidebarPalette.textStrong)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(loading)
                    .accessibilityIdentifier("RootTabs.Sidebar.SessionsRetry")
                }
                .padding(.horizontal, 10)
            }
            HStack(spacing: 0) {
                self.sessionSectionHeader(
                    self.statusFilter.scope.listTitle,
                    isCollapsed: self.$sessionsCollapsed,
                    id: "RootTabs.Sidebar.SessionsSection")
                if self.model.showsRefreshIndicator(for: pendingOwner) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.secondary)
                        .padding(.trailing, 10)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("RootTabs.Sidebar.SessionsRefreshProgress")
                }
            }
            .task(id: pendingOwner) { await self.model.delayRefreshIndicator(for: pendingOwner) }
            if !self.sessionsCollapsed {
                let rows = self.statusFilter.scope == .active
                    ? Self.sessionRows(
                        in: sections,
                        limit: self.sessionLimit,
                        collapsedParents: collapsedParents,
                        shownChildren: self.shownChildren)
                    : self.filteredRows(rowPass, collapsedParents: collapsedParents)
                if loading, rowPass.sessions.isEmpty {
                    self.loadingSessionsRow
                } else if rows.isEmpty, !hasPinnedSessions, errorText == nil {
                    // Offline, an empty list is the connection, not the absence of chats.
                    Text(self.appModel.isCommandSessionListAvailable
                        ? self.statusFilter.scope.emptyTitle
                        : String(localized: "Not connected"))
                        .font(OpenClawType.captionMedium)
                        .foregroundStyle(OpenClawSidebarPalette.muted)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 10)
                } else {
                    let list = ForEach(rows) { row in
                        self.sessionTreeRow(row, rowPass: rowPass)
                    }
                    if self.sessionsOnly {
                        LazyVStack(alignment: .leading, spacing: 4) { list }
                    } else {
                        list
                    }
                }

                if showsAllSessions {
                    self.viewAllSessionsButton
                }
            }
        }
    }

    private func filteredRows(_ pass: SessionRowPass, collapsedParents: Set<String>) -> [SessionFamilyRow] {
        let sessions = pass.sessions.filter {
            self.statusFilter.scope.includes($0, at: self.model.now) &&
                CommandCenterTab.isListedChatSession(
                    $0.key,
                    mainSessionKey: self.appModel.homeMainKey(for: $0),
                    defaultSessionKey: self.appModel.mainSessionKey)
        }
        let roots = SessionListGrouping.sections(
            sessions,
            knownCategories: [],
            needsApproval: {
                self.needsApproval($0.key, agentID: self.appModel.homeAgentID(for: $0), in: pass.approvals)
            },
            personalPins: self.appModel.displayedSidebarPins,
            homeKeys: Set(sessions.map { self.appModel.homeMainKey(for: $0) }))
            .flatMap(\.nodes)
        return SessionFamilyRows.rows(
            Array(roots.prefix(self.sessionLimit)),
            collapsed: collapsedParents,
            shownChildren: self.shownChildren)
    }

    private var viewAllSessionsButton: some View {
        Button {
            self.selectSidebarDestination(.sessions)
        } label: {
            HStack(spacing: 5) {
                Text(String(localized: "View all"))
                    .font(OpenClawType.subheadMedium)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(OpenClawSidebarPalette.muted)
        .accessibilityIdentifier("RootTabs.Sidebar.ViewAllSessions")
    }

    private func pagesSection(approvals: [OpenClawChatAttentionRequest]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            self.homeRow(approvals: approvals)
            ForEach(self.pinnedPages) { destination in
                self.destinationButton(destination)
            }
            self.morePagesButton
        }
    }

    private var morePagesButton: some View {
        Button(action: self.showPagesEditor) {
            HStack(spacing: 10) {
                RootSidebarIcon(systemName: "square.grid.2x2")
                    .foregroundStyle(OpenClawSidebarPalette.text.opacity(0.82))
                Text(String(localized: "More"))
                    .font(OpenClawType.subheadMedium)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(OpenClawSidebarPalette.text)
        .accessibilityIdentifier("RootTabs.Sidebar.MorePages")
    }

    private func showPagesEditor() {
        self.openPagesEditor()
    }

    private var editPagesAction: some View {
        Button(action: self.showPagesEditor) {
            Label {
                Text(String(localized: "Edit Pages"))
                    .font(OpenClawType.subhead)
            } icon: {
                Image(systemName: "pencil")
            }
        }
    }

    /// The fixed first row opens the agent's main chat and carries its run/unread state.
    private func homeRow(approvals: [OpenClawChatAttentionRequest]) -> some View {
        let mainKey = self.resolvedMainSessionKey
        let needsApproval = self.needsApproval(mainKey, agentID: self.appModel.chatAgentId, in: approvals)
        let isSelected = self.selectedDestination == .chat &&
            self.resolvedSelectedSessionKey.caseInsensitiveCompare(mainKey) == .orderedSame
        let sessions = self.model.sessions
        let mainSession = sessions.indices.first { sessions[$0].key == mainKey }.map { sessions[$0] }
        let mark = SessionRowActivityMark(session: mainSession)
        return HStack(spacing: 0) {
            Button {
                self.appModel.openChat(sessionKey: mainKey)
                self.selectSidebarDestination(.chat)
            } label: {
                HStack(alignment: .sidebarTitleCenter, spacing: 10) {
                    // One bubble for the one main chat; Sessions, the plural, has two.
                    RootSidebarIcon(systemName: "bubble.left", pointSize: 16)
                        .foregroundStyle(OpenClawSidebarPalette.text.opacity(0.82))
                    Text(String(localized: "Main chat"))
                        .font(OpenClawType.subheadMedium)
                        .lineLimit(1)
                        .alignmentGuide(.sidebarTitleCenter) { $0[VerticalAlignment.center] }
                        .modifier(RootSidebarApprovalLabel(isVisible: needsApproval))
                    SessionRowActivityIndicator(mark: mark)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(OpenClawSidebarPalette.text)
            .background(isSelected ? OpenClawSidebarPalette.selection : Color.clear, in: RoundedRectangle(
                cornerRadius: OpenClawProMetric.controlRadius,
                style: .continuous))
            .accessibilityIdentifier("RootTabs.Sidebar.Destination.chat")
            .overlay(alignment: .leading) {
                OpenClawSessionColorStripe(color: mainSession?.color)
            }
            .accessibilityValue(Self.sessionAccessibilityValue(
                isPinned: false,
                isUnread: mainSession?.unread == true,
                isWorking: mark == .working,
                needsApproval: needsApproval))
            .contextMenu { self.editPagesAction }
            .tint(.primary)
            if let mainSession {
                self.questionBadge(for: mainSession)
            }
        }
    }

    private var footer: some View {
        let isGatewaySelected = self.selectedDestination == .gateway
        let isSettingsSelected = self.selectedDestination == .settings
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                self.headerIconButton(
                    systemName: "gearshape",
                    label: String(localized: "Settings"))
                {
                    self.selectSidebarDestination(.settings)
                }
                .background(
                    isSettingsSelected ? OpenClawSidebarPalette.selection : Color.clear,
                    in: RoundedRectangle(
                        cornerRadius: OpenClawProMetric.controlRadius,
                        style: .continuous))
                .accessibilityIdentifier("RootTabs.Sidebar.Destination.settings")
                .accessibilityAddTraits(isSettingsSelected ? .isSelected : [])

                RootSidebarGatewayControl(fallbackName: self.gatewayName) {
                    self.selectSidebarDestination(.gateway)
                }
                .glassEffect(.regular.interactive(), in: Circle())
                .background(isGatewaySelected ? OpenClawSidebarPalette.selection : Color.clear, in: RoundedRectangle(
                    cornerRadius: OpenClawProMetric.controlRadius,
                    style: .continuous))
                .accessibilityAddTraits(isGatewaySelected ? .isSelected : [])
                .layoutPriority(1)

                Spacer(minLength: 0)

                self.newChatButton
                    .frame(minWidth: 44)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var resolvedMainSessionKey: String {
        self.model.resolvedSessionKey(
            current: "main",
            mainSessionKey: self.appModel.mainSessionKey,
            activeAgentID: self.appModel.chatAgentId,
            sessionRoutingContract: self.appModel.chatSessionRoutingContract)
    }

    private var resolvedSelectedSessionKey: String {
        self.model.resolvedSessionKey(
            current: self.appModel.chatSessionKey,
            mainSessionKey: self.appModel.mainSessionKey,
            activeAgentID: self.appModel.chatAgentId,
            sessionRoutingContract: self.appModel.chatSessionRoutingContract)
    }

    private func visibleSessionSections(_ pass: SessionRowPass) -> [ChatSessionSidebarModel.Section] {
        let filter = self.model.sidebarAgentFilter
        let showSelection = filter == nil || filter == self.appModel.chatAgentId
        return self.model.sections(.init(
            sessions: pass.sessions,
            query: "",
            currentSessionKey: showSelection ? pass.selectedSessionKey : "",
            mainSessionKey: self.appModel.mainSessionKey,
            activeAgentID: filter,
            groups: pass.categories.enumerated().map { offset, name in
                OpenClawChatSessionGroup(name: name, position: offset)
            },
            rosterIsComplete: pass.roster.map { !$0.partial } ?? self.model.isSessionRosterComplete,
            sessionRoutingContract: self.appModel.chatSessionRoutingContract,
            now: self.model.now,
            personalPins: self.appModel.displayedSidebarPins,
            excludesMainSession: !self.sessionsOnly))
    }

    struct SessionLayout: Equatable {
        let pinnedNodes: [ChatSessionSidebarModel.Node]
        let sections: [ChatSessionSidebarModel.Section]
    }

    static func sessionLayout(_ sections: [ChatSessionSidebarModel.Section]) -> SessionLayout {
        guard let pinnedIndex = sections.firstIndex(where: { $0.id == "pinned" }) else {
            return SessionLayout(pinnedNodes: [], sections: sections)
        }
        var remainingSections = sections
        let pinnedSection = remainingSections.remove(at: pinnedIndex)
        return SessionLayout(
            pinnedNodes: pinnedSection.nodes,
            sections: remainingSections)
    }

    private static func sessionKeys(in sections: [ChatSessionSidebarModel.Section]) -> Set<String> {
        var keys = Set<String>()
        func collect(_ nodes: [ChatSessionSidebarModel.Node]) {
            for node in nodes {
                keys.insert(node.id)
                collect(node.children)
            }
        }
        for section in sections {
            collect(section.nodes)
        }
        return keys
    }

    static func sessionRows(
        in sections: [ChatSessionSidebarModel.Section],
        limit: Int = RootSidebar.recentSessionCap,
        collapsedParents: Set<String>,
        shownChildren: [String: Int] = [:]) -> [SessionFamilyRow]
    {
        let roots = ChatSessionSidebarModel.recentRoots(in: sections, limit: limit)
        return SessionFamilyRows.rows(roots, collapsed: collapsedParents, shownChildren: shownChildren)
    }

    static let recentSessionCap = 15

    /// Value inputs are shared within one render pass, never retained across a state change.
    private struct SessionRowPass {
        let selectedSessionKey: String
        let sessions: [OpenClawChatSessionEntry]
        let roster: HomeSessions?
        let categories: [String]
        let familyScope: String
        let expandedParents: Set<String>
        let approvals: [OpenClawChatAttentionRequest]
    }

    /// Each level of children moves in by this much.
    static let familyIndent: CGFloat = 18

    @ViewBuilder
    private func sessionTreeRow(
        _ row: SessionFamilyRow,
        rowPass: SessionRowPass) -> some View
    {
        switch row {
        case let .session(node, depth):
            HStack(spacing: 0) {
                self.sessionButton(node, rowPass: rowPass)
                if !node.children.isEmpty {
                    SessionFamilyDisclosure(
                        parentID: node.id,
                        childCount: node.children.count,
                        isExpanded: rowPass.expandedParents.contains(node.id),
                        chevronFont: .system(size: 11, weight: .semibold))
                    {
                        withAnimation(self.reduceMotion ? nil : .snappy(duration: 0.24)) {
                            self.model.familyExpansion.toggle(node.id, in: rowPass.familyScope)
                        }
                    }
                    .font(OpenClawType.caption2Medium)
                }
            }
            .padding(.leading, CGFloat(depth) * Self.familyIndent)
            .modifier(RootSidebarAnchoredRow(id: node.id, anchor: self.scrollAnchor))
        case let .showMore(parentID, depth, _, nextLimit):
            SessionFamilyShowMoreButton(
                leading: CGFloat(depth) * Self.familyIndent + 10)
            {
                withAnimation(self.reduceMotion ? nil : .snappy(duration: 0.24)) {
                    self.shownChildren[parentID] = nextLimit
                }
            }
            .font(OpenClawType.captionMedium)
            .accessibilityIdentifier("RootTabs.Sidebar.ShowMore.\(parentID)")
        }
    }

    private func sessionButton(
        _ node: ChatSessionSidebarModel.Node,
        rowPass: SessionRowPass) -> some View
    {
        let session = node.session
        let isSelected = session.key == rowPass.selectedSessionKey
        let agentID = self.appModel.homeAgentID(for: session)
        return HStack(spacing: 0) {
            RootSidebarSessionButton(
                session: session,
                agentID: agentID,
                showsAgent: self.model.sidebarAgentFilter == nil,
                isSelected: isSelected,
                mainSessionKey: self.appModel.homeMainKey(for: session),
                categories: rowPass.categories,
                isConnected: self.appModel.isOperatorGatewayConnected,
                needsApproval: self.needsApproval(session.key, agentID: agentID, in: rowPass.approvals),
                open: self.selectSession,
                refresh: self.refreshDrawer,
                fork: self.forkSession)
                .equatable()
            self.questionBadge(for: session)
        }
    }

    private func needsApproval(
        _ sessionKey: String,
        agentID: String?,
        in approvals: [OpenClawChatAttentionRequest]) -> Bool
    {
        approvals.contains { request in
            self.appModel.approvalTargetsSession(
                sourceSessionKey: request.sessionKey,
                sourceAgentID: request.agentID,
                sessionKey: sessionKey,
                agentID: agentID)
        }
    }

    @ViewBuilder
    private func questionBadge(for session: OpenClawChatSessionEntry) -> some View {
        if self.appModel.chatPresentation.isCurrent(appModel: self.appModel),
           ChatSessionSidebarModel.isSessionInActiveAgentScope(
               key: session.key, agentID: session.agentId, activeAgentID: self.appModel.chatAgentId),
           let questions = self.appModel.chatPresentation.viewModel?.pendingQuestionAttentionRequests,
           let summary = ChatSessionSidebarModel.attentionSummary(
               requests: questions,
               sessions: [session],
               mainSessionKey: self.resolvedMainSessionKey,
               activeAgentID: self.appModel.chatAgentId,
               sessionRoutingContract: self.appModel.chatSessionRoutingContract)
        {
            OpenClawChatAttentionBadge(
                summary: summary, targetID: session.key, presentation: self.$presentedAttention)
        }
    }

    static func sessionAccessibilityValue(
        isPinned: Bool,
        isUnread: Bool,
        isWorking: Bool = false,
        needsApproval: Bool = false) -> String
    {
        var states: [String] = []
        if needsApproval {
            states.append(String(localized: "Needs approval"))
        }
        if isWorking {
            states.append(SessionListGroup.working.title)
        }
        if isPinned {
            states.append(String(localized: "Pinned"))
        }
        if isUnread {
            states.append(String(localized: "Unread"))
        }
        return states.joined(separator: ", ")
    }

    private func destinationButton(_ destination: RootTabs.SidebarDestination) -> some View {
        let isSelected = destination == self.selectedDestination
        let needsAttention = destination == .cron &&
            (self.model.failedCronJobCount > 0 || self.model.overdueCronJobCount > 0)
        return Button {
            self.selectSidebarDestination(destination)
        } label: {
            HStack(spacing: 10) {
                RootSidebarIcon(
                    systemName: RootSidebarIcon.symbolName(for: destination),
                    pointSize: RootSidebarIcon.pagePointSize(for: destination))
                    .foregroundStyle(OpenClawSidebarPalette.text.opacity(0.82))
                    .overlay(alignment: .topTrailing) {
                        if needsAttention {
                            Circle()
                                .fill(OpenClawSidebarPalette.accent)
                                .frame(width: 6, height: 6)
                                .offset(x: 1, y: -1)
                                .accessibilityHidden(true)
                        }
                    }
                Text(destination.sidebarTitle)
                    .font(OpenClawType.subheadMedium)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(OpenClawSidebarPalette.text)
        .background(isSelected ? OpenClawSidebarPalette.selection : Color.clear, in: RoundedRectangle(
            cornerRadius: OpenClawProMetric.controlRadius,
            style: .continuous))
        .accessibilityIdentifier("RootTabs.Sidebar.Destination.\(destination.rawValue)")
        .accessibilityValue(needsAttention ? String(localized: "Attention") : "")
        .contextMenu { self.editPagesAction }
        .tint(.primary)
    }

    private func sessionSectionHeader(
        _ title: String,
        isCollapsed: Binding<Bool>,
        id: String) -> some View
    {
        SessionSectionHeader(title: title, isCollapsed: isCollapsed, id: id)
    }

    private var gatewayName: String {
        Self.gatewayName(
            serverName: self.appModel.gatewayServerName,
            remoteAddress: self.appModel.gatewayRemoteAddress)
    }

    static func gatewayName(serverName: String?, remoteAddress: String?) -> String {
        for candidate in [serverName, remoteAddress] {
            let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return String(localized: "Connection")
    }

    private func refreshDrawer() async {
        if self.statusFilter.scope == .archived {
            await self.statusFilter.loadArchived(appModel: self.appModel, allAgents: true)
            return
        }
        self.model.refreshHomeSessions()
        await self.model.refreshSessions(appModel: self.appModel)
    }

    private func forkSession(_ session: OpenClawChatSessionEntry) {
        Task {
            do {
                let key = try await self.appModel.makeChatTransport().forkSession(
                    parentKey: session.key,
                    fromLastCompleted: session.hasActiveRun == true)
                if let id = self.appModel.homeAgentID(for: session), id != self.appModel.chatAgentId {
                    self.appModel.setSelectedAgentId(id)
                }
                self.appModel.openChat(sessionKey: key)
                self.selectSidebarDestination(.chat)
                await self.refreshDrawer()
            } catch {
                self.appModel.toasts.post(.failure(
                    String(
                        format: String(localized: "Couldn’t fork “%@”."),
                        SessionPresentation.title(session)),
                    retry: { self.forkSession(session) }))
            }
        }
    }

    private func selectSidebarDestination(_ destination: RootTabs.SidebarDestination) {
        self.selectDestination(destination)
    }
}

/// Session updates redraw the drawer and its attention badges, not the presented native menu.
private struct RootSidebarAgentIdentity: View {
    @Environment(NodeAppModel.self) private var appModel
    @Binding var selection: String?

    var body: some View {
        let agents = self.appModel.displayAgents
        let selected = agents.first { $0.id == self.selection }
        let allAgents = String(localized: "All agents")
        let title = selected.map { AgentIdentityPresentation.displayName(for: $0) } ?? allAgents
        Menu {
            Picker(selection: self.$selection) {
                Label(allAgents, systemImage: "person.2.fill")
                    .font(OpenClawType.subheadSemiBold)
                    .tag(nil as String?)
                ForEach(agents, id: \.id) { agent in
                    AgentMenuLabel(agent: agent)
                        .font(OpenClawType.subheadSemiBold)
                        .tag(Optional(agent.id))
                }
            } label: {
                Text(String(localized: "Agent"))
                    .font(OpenClawType.subheadSemiBold)
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 9) {
                if let selected {
                    AgentAvatarBadge(agent: selected, size: 36)
                } else {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(OpenClawSidebarPalette.selection, in: Circle())
                }
                Text(verbatim: title)
                    .font(OpenClawType.subheadSemiBold(growingBelowDefaultBy: 2))
                    .foregroundStyle(OpenClawSidebarPalette.textStrong)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(OpenClawSidebarPalette.muted)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityIdentifier("RootTabs.Sidebar.AgentSelector")
        .accessibilityLabel(String(localized: "Agent"))
        .accessibilityValue(title)
        .onChange(of: agents.map(\.id), initial: true) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
        }
    }
}

/// Shared Pages editor for the sidebar and Settings.
struct RootSidebarPagesEditor: View {
    @Environment(NodeAppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .footnote) private var tileWidth: CGFloat = 98
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("phone.moreOrder") private var moreOrder = ""
    @GestureState private var holdingTile = false
    @AppStorage(RootTabs.pinnedSidebarPagesStorageKey) private var pinnedPagesStorage: String = ""

    let onSelect: (RootTabs.SidebarDestination) -> Void
    var presentedAsSheet = true
    var phoneLayout: Binding<PhoneTabLayout>?
    var tabEditor: PhoneTabEditor?
    var headerSidebarAction: OpenClawSidebarHeaderAction?

    private var pinnedPages: [RootTabs.SidebarDestination] {
        RootTabs.pinnedSidebarPages(from: self.pinnedPagesStorage)
    }

    private var pages: [RootTabs.SidebarDestination] {
        RootTabs.pinnableSidebarPages.filter { $0 != .desktop || self.appModel.isDesktopObserveAvailable }
    }

    var body: some View {
        if let phoneLayout, let tabEditor {
            self.pageGrid(layout: phoneLayout, editor: tabEditor)
                .tint(.primary)
        } else if self.presentedAsSheet {
            NavigationStack {
                self.pageList
                    .toolbar {
                        OpenClawSheetCloseItem { self.dismiss() }
                    }
            }
            .tint(.primary)
            .openClawSheetHeaderEdge()
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            // Below full height iOS draws the sheet as glass and the grouped rows turn a
            // translucent gray; at full height it switches to the opaque grouped background with
            // white rows. One opaque grouped background keeps the rows the same at every height.
            .presentationBackground(Color(uiColor: .systemGroupedBackground))
        } else {
            self.pageList
                .tint(.primary)
        }
    }

    private var pageList: some View {
        List {
            ForEach(self.pages) { destination in
                self.pageRow(destination)
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 8))
            }
        }
        .listStyle(.insetGrouped)
        .contentMargins(.top, 4, for: .scrollContent)
        .navigationTitle(String(localized: "Pages"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var orderedPages: [RootTabs.SidebarDestination] {
        let saved = RootTabs.sidebarPages(from: self.moreOrder)
        return saved + RootTabs.pinnableSidebarPages.filter { !saved.contains($0) }
    }

    private func pageGrid(layout: Binding<PhoneTabLayout>, editor: PhoneTabEditor) -> some View {
        let editing = editor.editing
        let order = self.orderedPages
        let available = self.pages
        let tabs = layout.wrappedValue.pages
        let pages = order.filter { $0 != .sessions && available.contains($0) && !tabs.contains($0) }
        let displayed = (editor.order ?? pages).filter { editor.proposedTabs == nil || editor.page != $0 }
        return ScrollView {
            let column = GridItem(.adaptive(minimum: self.tileWidth), spacing: 12, alignment: .top)
            LazyVGrid(columns: [column], spacing: 28) {
                ForEach(displayed) { destination in
                    self.pageTile(destination, layout: layout, editor: editor)
                        .opacity(editor.page == destination ? 0 : 1)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                            editor.frames[destination] = $0
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 24)
            .animation(self.reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.12), value: displayed)
        }
        .scrollDisabled(self.holdingTile)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: editing ? 0.1 : 0.28)
                .sequenced(before: DragGesture(minimumDistance: editing ? 4 : 12, coordinateSpace: .global))
                .updating(self.$holdingTile) { value, holding, _ in
                    if case .second(true, _) = value { holding = true }
                }
                .onChanged { value in
                    guard case let .second(true, drag?) = value else { return }
                    editor.move(drag, pages: pages, layout: layout.wrappedValue, rtl: self.direction == .rightToLeft)
                }
                .onEnded { _ in
                    editor.finish(
                        layout: layout, savedOrder: self.$moreOrder, allPages: order, reduceMotion: self.reduceMotion)
                })
        .onChange(of: self.holdingTile) { _, holding in
            if !holding, !editor.settling { editor.cancel() }
        }
        .onDisappear {
            editor.cancel()
            editor.editing = false
        }
        .sensoryFeedback(.selection, trigger: displayed) { _, _ in self.holdingTile }
        .background(OpenClawBrand.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if editing {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        editor.cancel()
                        editor.editing = false
                    }
                    .tint(Color(uiColor: OpenClawBrand.uiInfo))
                }
            } else {
                if let headerSidebarAction {
                    OpenClawSidebarToolbarItem(action: headerSidebarAction, placement: .topBarLeading)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    RootSidebarGatewayControl(fallbackName: RootSidebar.gatewayName(
                        serverName: self.appModel.gatewayServerName,
                        remoteAddress: self.appModel.gatewayRemoteAddress))
                    {
                        self.onSelect(.gateway)
                    }
                    let settings = RootTabs.SidebarDestination.settings
                    Button(settings.sidebarTitle, systemImage: settings.systemImage) {
                        self.onSelect(.settings)
                    }
                    .accessibilityIdentifier("RootTabs.Sidebar.Destination.settings")
                }
            }
        }
    }

    @ViewBuilder
    private func pageTile(
        _ destination: RootTabs.SidebarDestination,
        layout: Binding<PhoneTabLayout>,
        editor: PhoneTabEditor) -> some View
    {
        let pinned = self.pinnedPages.contains(destination)
        let action = pinned ? String(localized: "Unpin") : String(localized: "Pin")
        let tile = Button {
            if !editor.editing { self.onSelect(destination) }
        } label: {
            VStack(spacing: 10) {
                Image(systemName: destination.phoneTabIcon)
                    .font(.system(size: 28, weight: .medium))
                    .frame(width: 68, height: 68)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 19))
                    .overlay(alignment: .topTrailing) {
                        if pinned {
                            Image(systemName: "pin.circle.fill")
                                .font(.system(size: 19))
                                .foregroundStyle(OpenClawBrand.canvas, OpenClawBrand.textStrong)
                                .background(OpenClawBrand.canvas, in: Circle())
                                .offset(x: 4, y: -4)
                        }
                    }
                    .accessibilityHidden(true)
                Text(verbatim: destination.phoneTabTitle)
                    .font(OpenClawType.footnoteMedium)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(OpenClawBrand.textStrong)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(pinned ? String(localized: "Pinned") : String(localized: "Not pinned"))
        .accessibilityAction(named: Text(verbatim: action)) { self.togglePinnedPage(destination) }
        if editor.editing {
            tile
        } else {
            tile.contextMenu {
                Button("Reorder", systemImage: "arrow.up.arrow.down") { editor.editing = true }
                if layout.wrappedValue.hasSpace {
                    Button("Add to Tab Bar", systemImage: "plus.circle") {
                        _ = layout.wrappedValue.place(destination)
                    }
                }
                Button(action, systemImage: pinned ? "pin.slash" : "pin") {
                    self.togglePinnedPage(destination)
                }
            }
        }
    }

    private func togglePinnedPage(_ destination: RootTabs.SidebarDestination) {
        var pages = self.pinnedPages
        if let index = pages.firstIndex(of: destination) {
            pages.remove(at: index)
        } else {
            pages.append(destination)
        }
        self.pinnedPagesStorage = RootTabs.pinnedSidebarPagesStorage(pages)
    }

    private func pageRow(_ destination: RootTabs.SidebarDestination) -> some View {
        let isPinned = self.pinnedPages.contains(destination)
        return HStack(spacing: 10) {
            Button {
                self.onSelect(destination)
            } label: {
                Label {
                    Text(destination.sidebarTitle)
                        .font(SettingsType.label)
                } icon: {
                    NativeSettingsRowIcon(systemName: RootSidebarIcon.symbolName(for: destination))
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                self.togglePinnedPage(destination)
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(SettingsType.label)
                    .foregroundStyle(isPinned ? OpenClawSidebarPalette.text : OpenClawSidebarPalette.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(destination.sidebarTitle)
            .accessibilityValue(
                isPinned
                    ? String(localized: "Pinned")
                    : String(localized: "Not pinned"))
        }
    }
}

extension View {
    func rootSidebarGlassCircle() -> some View {
        self.frame(width: 44, height: 44)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: Circle())
    }
}

/// One optical size for navigation and session glyphs in the sidebar.
struct RootSidebarIcon: View {
    let systemName: String
    var pointSize: CGFloat = 18

    var body: some View {
        Image(systemName: self.systemName)
            .font(.system(size: self.pointSize, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }

    /// A session's mark in search results and on the Sessions page.
    static let sessionSymbol = "bubble.left"

    /// The muted 15 pt mark that leads a list row in search and on the Sessions page.
    static func listMark(systemName: String) -> some View {
        RootSidebarIcon(systemName: systemName, pointSize: 15)
            .foregroundStyle(OpenClawSidebarPalette.muted)
    }

    static func pagePointSize(for destination: RootTabs.SidebarDestination) -> CGFloat {
        switch destination {
        case .usage, .cron: 19
        default: 16
        }
    }

    static func symbolName(for destination: RootTabs.SidebarDestination) -> String {
        switch destination {
        case .files: "folder"
        default: destination.systemImage
        }
    }
}
