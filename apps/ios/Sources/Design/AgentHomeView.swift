import OpenClawChatUI
import OpenClawKit
import OpenClawProtocol
import SwiftUI

extension NodeAppModel {
    var homeQuestions: [OpenClawChatAttentionRequest] {
        guard self.chatPresentation.isCurrent(appModel: self) else { return [] }
        return self.chatPresentation.viewModel?.pendingQuestionAttentionRequests ?? []
    }
}

struct AgentHomeView: View {
    @Environment(NodeAppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .subheadline) private var agentCardMinHeight: CGFloat = 54
    @AppStorage(RootTabs.pinnedSidebarPagesStorageKey) private var pinnedPages = ""
    @State private var roster: HomeSessions?
    @State private var showsCreateAgent = false
    @Binding var showsAllSessions: Bool
    @State private var jobID: String?

    let model: RootSidebarModel
    let bottomInset: CGFloat
    let selectDestination: (RootTabs.SidebarDestination) -> Void
    let openSearch: () -> Void
    let openApprovals: () -> Void

    var body: some View {
        NavigationStack {
            self.content
                .navigationDestination(isPresented: self.$showsAllSessions) {
                    CommandSessionsScreen(
                        sidebarModel: self.model,
                        homeSessions: self.roster,
                        headerSidebarAction: OpenClawSidebarHeaderAction(
                            systemName: "chevron.left",
                            accessibilityLabel: .localized("Back"),
                            accessibilityIdentifier: "Home.Back",
                            action: { self.showsAllSessions = false }),
                        openChat: { self.selectDestination(.chat) },
                        openSearch: self.openSearch)
                        .padding(.bottom, self.bottomInset)
                }
        }
        .sheet(isPresented: self.$showsCreateAgent) {
            CreateAgentSheet { self.selectDestination(.chat) }
        }
        .task(id: self.observedAgents) {
            guard !self.observedAgents.isEmpty else {
                self.roster = nil
                return
            }
            await self.model.observeHomeSessions(appModel: self.app) { self.roster = $0 }
        }
    }

    private var content: some View {
        let agents = self.app.displayAgents
        let requests = (self.app.homeQuestions + self.app.pendingApprovalAttentionRequests)
            .sorted { $0.createdAtMs < $1.createdAtMs }
        let failures = self.model.failedHomeJobs(appModel: self.app)
        let sessions = self.visibleSessions
        let working = sessions.filter { SessionListGrouping.isWorking($0) }
        let recent = sessions.filter { !SessionListGrouping.isWorking($0) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                self.header
                if !requests.isEmpty || !failures.isEmpty {
                    self.attention(requests, failures: failures)
                }
                if !agents.isEmpty || self.app.isOperatorGatewayConnected {
                    self.agentStrip(agents, requests: requests, working: working, recent: recent)
                }
                if !working.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        self.heading(String(localized: "Currently working"), count: working.count)
                        self.sessionRows(working)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        self.heading(String(localized: "Recent sessions"))
                        Spacer()
                        Button {
                            self.selectDestination(.sessions)
                        } label: {
                            Text(String(localized: "All sessions"))
                                .font(OpenClawType.subheadSemiBold)
                                .foregroundStyle(OpenClawBrand.textSecondary)
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("Home.AllSessions")
                    }
                    if self.roster?.partial ?? (self.model.sessionErrorText != nil) {
                        Text(String(localized: "Some sessions couldn’t load. Pull down to retry."))
                            .font(OpenClawType.footnote)
                            .foregroundStyle(OpenClawBrand.textSecondary)
                    }
                    if recent.isEmpty {
                        if self.model.isRefreshing {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Button {
                                self.selectDestination(.chat)
                            } label: {
                                self.row(
                                    agentID: self.app.chatAgentId,
                                    title: String(localized: "Open chat"),
                                    subtitle: self.app.chatAgentName)
                            }
                            .accessibilityIdentifier("Home.OpenChat")
                            .homePanel()
                        }
                    } else {
                        self.sessionRows(Array(recent.prefix(6)))
                    }
                }
                self.shortcuts
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 20 + self.bottomInset)
        }
        .buttonStyle(.plain)
        .foregroundStyle(OpenClawBrand.textStrong)
        .background(OpenClawBrand.canvas)
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: self.$jobID) { id in
            AutomationsScreen(gatewayID: self.app.chatTranscriptCacheGatewayID, initialJobID: id)
                .padding(.bottom, self.bottomInset)
        }
        .refreshable {
            await self.model.refresh(appModel: self.app)
            await self.app.refreshPendingApprovalInbox()
            self.model.refreshHomeSessions()
        }
    }

    private var observedAgents: [String] {
        guard self.scenePhase == .active,
              self.app.isOperatorGatewayConnected || self.app.isScreenshotFixtureModeEnabled,
              self.app.displayAgents.count > 1 else { return [] }
        return self.app.displayAgents.map(\.id)
    }

    private var visibleSessions: [OpenClawChatSessionEntry] {
        let pins = self.app.displayedSidebarPins
        let now = self.model.now
        let rows = self.roster?
            .rows ?? (self.model.isPreparingDrawerSessions(appModel: self.app) ? [] : self.model.sessions)
        return rows.filter { row in
            CommandCenterTab.isListedChatSession(
                row.key, mainSessionKey: self.app.homeMainKey(for: row), defaultSessionKey: self.app.mainSessionKey) &&
                SessionStatusScope.active.includes(row, at: now)
        }.map { pins?.project($0) ?? $0 }.sorted { lhs, rhs in
            if (lhs.pinned == true) != (rhs.pinned == true) { return lhs.pinned == true }
            return (lhs.lastActivityAt ?? lhs.updatedAt ?? 0) > (rhs.lastActivityAt ?? rhs.updatedAt ?? 0)
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(String(localized: "Home"))
                .font(OpenClawType.title1)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: self.openSearch) {
                Image(systemName: "magnifyingglass").rootSidebarGlassCircle()
            }
            .accessibilityLabel(String(localized: "Search"))
            .accessibilityIdentifier("Home.Search")
            Button {
                self.app.requestNewChat()
                self.selectDestination(.chat)
            } label: {
                Image(systemName: "square.and.pencil").rootSidebarGlassCircle()
            }
            .disabled(!self.app.isOperatorGatewayConnected)
            .accessibilityLabel(String(localized: "New Chat"))
        }
        .padding(.top, 8)
    }

    private func heading(_ title: String, count: Int? = nil) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: title).font(OpenClawType.title3SemiBold)
            if let count {
                Text(count, format: .number)
                    .font(OpenClawType.captionSemiBold)
                    .foregroundStyle(OpenClawBrand.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(OpenClawBrand.selection, in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func attention(_ requests: [OpenClawChatAttentionRequest], failures: [CronJob]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            self.heading(String(localized: "Needs attention"), count: requests.count + failures.count)
            VStack(spacing: 0) {
                ForEach(requests, id: \.homeRowID) { request in
                    let question = request.kind == .question
                    let label = question ? String(localized: "Question") : String(localized: "Approval")
                    let session = request.sessionKey.flatMap { key in
                        self.roster?.rows.first { $0.key == key } ?? self.model.sessionsByKey[key]
                    }
                    let agentID = request.homeAgentID ?? session.flatMap(self.agentID)
                    let title = session.flatMap { SessionPresentation.title($0, includesRoutingFallback: false) }
                    Button {
                        if let key = request.sessionKey {
                            self.app.openChat(sessionKey: key)
                            self.selectDestination(.chat)
                        } else if question {
                            self.selectDestination(.chat)
                        } else {
                            self.openApprovals()
                        }
                    } label: {
                        self.row(
                            agentID: agentID,
                            title: question ? request.preview : title ?? String(localized: "Review request"),
                            subtitle: self.caption(label, agent: agentID),
                            attention: question
                                ? ("questionmark.bubble.fill", OpenClawBrand.accentFill)
                                : ("hand.raised.fill", OpenClawBrand.warn))
                    }
                    .accessibilityIdentifier(question ? "Home.Question" : "Home.Approval")
                    if request != requests.last || !failures.isEmpty { Divider().padding(.leading, 62) }
                }
                ForEach(failures, id: \.id) { job in
                    let agentID = job.agentid ?? self.app.gatewayDefaultAgentId
                    Button {
                        self.jobID = job.id
                    } label: {
                        self.row(
                            agentID: agentID,
                            title: job.displayname ?? job.name,
                            subtitle: self.caption(String(localized: "Automation failed"), agent: agentID),
                            attention: ("exclamationmark.triangle.fill", OpenClawBrand.danger))
                    }
                    if job.id != failures.last?.id { Divider().padding(.leading, 62) }
                }
            }
            .homePanel()
        }
    }

    private func caption(_ label: String, agent: String?) -> String {
        guard let agent else { return label }
        return "\(self.app.chatAgentDisplayName(for: agent)) · \(label)"
    }

    private func agentStrip(
        _ agents: [AgentSummary],
        requests: [OpenClawChatAttentionRequest],
        working: [OpenClawChatSessionEntry],
        recent: [OpenClawChatSessionEntry]) -> some View
    {
        let busy = self.roster?.workingAgents ?? Set(working.compactMap(self.agentID))
        let waiting = Set(requests.compactMap(\.homeAgentID))
        let unread = Set(recent.filter { $0.unread == true }.compactMap(self.agentID))
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                self.heading(String(localized: "My agents"), count: agents.count)
                Spacer()
                Button {
                    self.showsCreateAgent = true
                } label: {
                    Label("Create", systemImage: "plus")
                        .font(OpenClawType.subheadSemiBold)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 32)
                        .background(OpenClawBrand.selection, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Create agent")
                .accessibilityIdentifier("Home.CreateAgent")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(agents, id: \.id) { agent in
                        let selected = agent.id == self.app.chatAgentId
                        Button {
                            self.app.openAgentChat(agent.id)
                            self.selectDestination(.chat)
                        } label: {
                            HStack(spacing: 10) {
                                AgentAvatarBadge(agent: agent, size: 40, prominent: true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: self.app.chatAgentDisplayName(for: agent.id))
                                        .font(OpenClawType.subheadSemiBold)
                                        .multilineTextAlignment(.leading)
                                    if busy.contains(agent.id) {
                                        self.status(String(localized: "Working"), color: OpenClawBrand.ok)
                                    } else if waiting.contains(agent.id) {
                                        self.status(String(localized: "Waiting"), color: OpenClawBrand.warn)
                                    } else if unread.contains(agent.id) {
                                        self.status(String(localized: "Unread"), color: OpenClawBrand.accentFill)
                                    } else {
                                        Text(selected ? String(localized: "Current") : String(localized: "Open chat"))
                                            .font(OpenClawType.captionMedium)
                                            .foregroundStyle(OpenClawBrand.textSecondary)
                                    }
                                }
                                .frame(minWidth: 66, maxWidth: 190, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(minHeight: self.agentCardMinHeight, maxHeight: .infinity)
                            .padding(12)
                            .homePanel()
                            .overlay {
                                if selected {
                                    RoundedRectangle(cornerRadius: 18).strokeBorder(
                                        OpenClawBrand.textStrong.opacity(0.55),
                                        lineWidth: 1.5)
                                }
                            }
                        }
                        .accessibilityIdentifier("Home.Agent.\(agent.id)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -18)
        }
    }

    private func status(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: text).font(OpenClawType.captionMedium)
                .foregroundStyle(OpenClawBrand.textSecondary)
        }
    }

    private func agentID(_ session: OpenClawChatSessionEntry) -> String? {
        self.app.homeAgentID(for: session)
    }

    private func sessionRows(_ sessions: [OpenClawChatSessionEntry]) -> some View {
        VStack(spacing: 0) {
            ForEach(sessions, id: \.key) { session in
                Button {
                    self.app.openHomeSession(session)
                    self.selectDestination(.chat)
                } label: {
                    let agent = self.agentID(session) ?? self.app.chatAgentId
                    let name = self.app.chatAgentDisplayName(for: agent)
                    let title = SessionPresentation.title(session)
                    self.row(
                        agentID: agent,
                        title: title == name ? String(localized: "Main chat") : title,
                        subtitle: name,
                        session: session)
                }
                .accessibilityIdentifier("Home.Session.\(session.key)")
                if session.key != sessions.last?.key { Divider().padding(.leading, 62) }
            }
        }
        .homePanel()
    }

    private func row(
        agentID: String?,
        title: String,
        subtitle: String,
        session: OpenClawChatSessionEntry? = nil,
        attention: (icon: String, tint: Color)? = nil) -> some View
    {
        HStack(spacing: 12) {
            if let agentID, let agent = self.app.displayAgents.first(where: { $0.id == agentID }) {
                AgentAvatarBadge(agent: agent, size: 36, prominent: true)
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .frame(width: 36, height: 36)
                    .foregroundStyle(OpenClawBrand.textTertiary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(OpenClawType.subheadSemiBold).lineLimit(2)
                Text(verbatim: subtitle).font(OpenClawType.captionMedium)
                    .foregroundStyle(OpenClawBrand.textSecondary)
            }
            Spacer(minLength: 0)
            if let session {
                if session.unread == true { Circle().fill(OpenClawBrand.accentFill).frame(width: 7, height: 7) }
                if session.pinned == true {
                    Image(systemName: "pin.fill")
                        .font(OpenClawType.caption)
                        .foregroundStyle(OpenClawBrand.textSecondary)
                }
                if let ms = session.lastActivityAt ?? session.updatedAt, ms > 0 {
                    Text(verbatim: SessionPresentation.relativeTimeText(forMilliseconds: ms))
                        .font(OpenClawType.caption)
                        .foregroundStyle(OpenClawBrand.textSecondary)
                }
            } else {
                HStack(spacing: 8) {
                    if let attention {
                        Image(systemName: attention.icon)
                            .foregroundStyle(attention.tint)
                            .frame(width: 26, height: 26)
                            .background(attention.tint.opacity(0.1), in: Circle())
                    }
                    Image(systemName: "chevron.right").foregroundStyle(OpenClawBrand.textTertiary)
                }
                .accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var shortcuts: some View {
        let pages = RootTabs.pinnedSidebarPages(from: self.pinnedPages).filter {
            $0 != .sessions && ($0 != .desktop || self.app.isDesktopObserveAvailable)
        }
        if !pages.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(pages) { page in
                        Button {
                            self.selectDestination(page)
                        } label: {
                            Label(page.sidebarTitle, systemImage: page.systemImage)
                                .font(OpenClawType.subheadMedium)
                                .padding(.horizontal, 14)
                                .frame(minHeight: 44)
                                .background(OpenClawBrand.surfaceRaised, in: Capsule())
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }
}

extension OpenClawChatAttentionRequest {
    fileprivate var homeAgentID: String? {
        self.agentID ?? OpenClawChatSessionKey.agentID(from: self.sessionKey)
    }

    fileprivate var homeRowID: String {
        "\(self.kind):\(self.id)"
    }
}

extension View {
    fileprivate func homePanel() -> some View {
        self.background(OpenClawBrand.surfaceRaised, in: RoundedRectangle(cornerRadius: 18))
    }
}
