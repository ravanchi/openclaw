import OpenClawChatUI
import OpenClawKit
import OpenClawProtocol
import SwiftUI

extension NodeAppModel {
    func homeAgentID(for job: CronJob) -> String? {
        job.agentid?.trimmedNonEmpty ?? OpenClawChatSessionKey.agentID(from: job.sessionkey) ??
            self.gatewayDefaultAgentId
    }

    var homeQuestions: [OpenClawChatAttentionRequest] {
        guard self.chatPresentation.isCurrent(appModel: self) else { return [] }
        return self.chatPresentation.viewModel?.pendingQuestionAttentionRequests ?? []
    }
}

struct HomeActivity: Identifiable {
    enum Source {
        case chat(OpenClawChatSessionEntry)
        case automation(CronJob)
    }

    let source: Source
    let date: Date
    let run: AuditActivityAgentRunV1?

    var id: String {
        if let run { return run.eventid }
        switch self.source {
        case let .chat(session): return session.key
        case let .automation(job): return job.id
        }
    }

    init?(_ session: OpenClawChatSessionEntry, waiting: Set<String>) {
        guard !session.isIncognitoSession, !SessionListGrouping.isWorking(session),
              !waiting.contains(session.key),
              let ms = session.lastActivityAt ?? session.updatedAt, ms > 0 else { return nil }
        self.source = .chat(session)
        self.run = nil
        self.date = Date(timeIntervalSince1970: ms / 1000)
    }

    private init(run: AuditActivityAgentRunV1, source: Source) {
        self.run = run
        self.source = source
        self.date = Date(timeIntervalSince1970: Double(run.occurredat) / 1000)
    }

    @MainActor static func timeline(
        _ runs: [AuditActivityAgentRunV1],
        sessions: [OpenClawChatSessionEntry],
        jobs: [CronJob],
        app: NodeAppModel) -> [Self]
    {
        guard !runs.isEmpty else { return [] }
        let byKey = Dictionary(sessions.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(grouping: sessions.filter { $0.sessionId != nil }, by: \.sessionId)
        return runs.compactMap { run in
            if let key = run.sessionkey {
                let parts = key.split(separator: ":", omittingEmptySubsequences: false)
                let base = parts.first == "agent" ? parts.dropFirst(2) : parts[...]
                if base.first == "cron" {
                    guard let id = base.dropFirst().first, let job = jobs.first(where: { $0.id == id }),
                          app.homeAgentID(for: job) == run.agentid,
                          parts.first != "agent" || OpenClawChatSessionKey.agentID(from: key) == run.agentid
                    else { return nil }
                    return Self(run: run, source: .automation(job))
                }
            }
            let session: OpenClawChatSessionEntry?
            if let key = run.sessionkey {
                session = byKey[key]
            } else if let id = run.sessionid, let matches = byID[id], matches.count == 1 {
                session = matches.first
            } else {
                return nil
            }
            guard let session, !session.isIncognitoSession,
                  run.sessionid == nil || run.sessionid == session.sessionId,
                  app.homeAgentID(for: session) == run.agentid
            else { return nil }
            return Self(run: run, source: .chat(session))
        }
    }

    static func runStart(for session: OpenClawChatSessionEntry, now: Date = .now) -> Date? {
        guard session.hasActiveRun == true, session.status != "queued",
              let ms = session.startedAt, ms > 0, ms <= now.timeIntervalSince1970 * 1000,
              (session.endedAt ?? 0) < ms else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    var recap: String? {
        guard case let .chat(session) = self.source,
              !SessionListGrouping.isWorking(session),
              self.run == nil || session.lastRunId == self.run?.runid,
              let summary = session.activitySummary, summary.state == "current" else { return nil }
        return summary.text?.trimmedNonEmpty
    }

    var outcome: String {
        let status: String? = if let run {
            run.status.value as? String
        } else if case let .chat(session) = self.source {
            session.status
        } else {
            nil
        }
        return switch status {
        case "done", "succeeded": String(localized: "Completed")
        case "failed": String(localized: "Failed")
        case "timeout", "timed_out": String(localized: "Timed out")
        case "blocked": String(localized: "Blocked")
        case "cancelled": String(localized: "Cancelled")
        case "interrupted", "killed": String(localized: "Stopped")
        default: String(localized: "Updated")
        }
    }
}

struct AgentHomeView: View {
    @Environment(NodeAppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .subheadline) private var agentCardMinHeight: CGFloat = 54
    @AppStorage(RootTabs.pinnedSidebarPagesStorageKey) private var pinnedPages = ""
    @State private var roster: HomeSessions?
    @State private var history = HomeRunHistory()
    @State private var activityLimit = 6
    @State private var showsCreateAgent = false
    @State private var showsCreateAutomation = false
    @Binding var showsAllSessions: Bool
    @State private var jobID: String?
    @State private var showsAllAutomations = false

    let model: RootSidebarModel
    let bottomInset: CGFloat
    let selectDestination: (RootTabs.SidebarDestination) -> Void
    let openSearch: () -> Void
    let openApprovals: () -> Void

    var body: some View {
        let agentIDs = self.scenePhase == .active ? self.observedAgents : nil
        NavigationStack {
            self.content
                .task(id: agentIDs) {
                    guard let agentIDs else { return }
                    guard !agentIDs.isEmpty else {
                        self.history = HomeRunHistory()
                        return
                    }
                    while !Task.isCancelled {
                        await self.history.load(app: self.app)
                        if self.app.isLocalChatFixtureEnabled { return }
                        do {
                            try await Task.sleep(for: .seconds(self.history.failed ? 60 : 20))
                        } catch { return }
                    }
                }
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
        .sheet(isPresented: self.$showsCreateAutomation) {
            AutomationsScreen(gatewayID: self.app.chatTranscriptCacheGatewayID, onCreated: {
                Task { await self.model.refresh(appModel: self.app) }
            })
        }
        .task(id: agentIDs) {
            guard let agentIDs else { return }
            guard !agentIDs.isEmpty else {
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
        let recent = self.visibleSessions
        let live = self.app.isOperatorGatewayConnected || self.app.isLocalChatFixtureEnabled
        let working = live ? recent.filter { !$0.isIncognitoSession && SessionListGrouping.isWorking($0) } : []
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
                        self.heading(String(localized: "Happening now"), count: working.count)
                        VStack(spacing: 0) {
                            ForEach(working, id: \.key) { session in
                                self.sessionRow(session)
                                    .accessibilityIdentifier("Home.Working.\(session.key)")
                                if session.key != working.last?.key { Divider().padding(.leading, 62) }
                            }
                        }
                        .homePanel()
                    }
                }
                self.automations
                self.activity(recent, waiting: Set(requests.compactMap(\.sessionKey)))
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
            await self.history.load(app: self.app)
        }
    }

    private var observedAgents: [String] {
        guard self.app.isOperatorGatewayConnected || self.app.isScreenshotFixtureModeEnabled else { return [] }
        return self.app.displayAgents.map(\.id)
    }

    private var visibleSessions: [OpenClawChatSessionEntry] {
        let now = self.model.now
        let rows = self.roster?
            .rows ?? (self.model.isPreparingDrawerSessions(appModel: self.app) ? [] : self.model.sessions)
        return rows.filter { row in
            CommandCenterTab.isListedChatSession(
                row.key, mainSessionKey: self.app.homeMainKey(for: row), defaultSessionKey: self.app.mainSessionKey) &&
                SessionStatusScope.active.includes(row, at: now)
        }.sorted { lhs, rhs in
            (lhs.lastActivityAt ?? lhs.updatedAt ?? 0) > (rhs.lastActivityAt ?? rhs.updatedAt ?? 0)
        }
    }

    private func activity(_ sessions: [OpenClawChatSessionEntry], waiting: Set<String>) -> some View {
        let fallback = self.history.runs == nil && (self.history.failed || self.observedAgents.isEmpty)
        let entries = fallback
            ? Array(sessions.lazy.compactMap { HomeActivity($0, waiting: waiting) }.prefix(6))
            : HomeActivity.timeline(
                self.history.runs ?? [],
                sessions: sessions,
                jobs: self.model.homeJobs(appModel: self.app),
                app: self.app)
        let days = Dictionary(grouping: entries.prefix(self.activityLimit)) {
            Calendar.current.startOfDay(for: $0.date)
        }
        let partial = self.roster?.partial ?? (self.model.sessionErrorText != nil)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                self.heading(fallback ? String(localized: "Recent sessions") : String(localized: "Activity"))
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
            if fallback, self.history.failed {
                Text(String(localized: "Run history unavailable. Pull down to retry."))
                    .font(OpenClawType.footnote)
                    .foregroundStyle(OpenClawBrand.textSecondary)
            } else if partial || self.history.failed {
                Text(String(localized: "Some activity couldn’t load. Pull down to retry."))
                    .font(OpenClawType.footnote)
                    .foregroundStyle(OpenClawBrand.textSecondary)
            }
            if days.isEmpty, !partial, !self.history.failed {
                if self.model.isRefreshing || (!fallback && (self.roster == nil || self.history.runs == nil)) {
                    ProgressView().frame(maxWidth: .infinity)
                } else if self.history.nextCursor == nil {
                    Text(String(localized: "No recent activity"))
                        .font(OpenClawType.subhead)
                        .foregroundStyle(OpenClawBrand.textSecondary)
                }
            }
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                Text(verbatim: Self.activityDay(day))
                    .font(OpenClawType.captionSemiBold)
                    .foregroundStyle(OpenClawBrand.textSecondary)
                    .accessibilityAddTraits(.isHeader)
                let entries = days[day] ?? []
                VStack(spacing: 0) {
                    ForEach(entries) { entry in
                        self.activityRow(entry)
                            .accessibilityIdentifier("Home.Activity.\(entry.id)")
                        if entry.id != entries.last?.id { Divider().padding(.leading, 62) }
                    }
                }
                .homePanel()
            }
            if entries.count > self.activityLimit || self.history.nextCursor != nil {
                Button {
                    if entries.count > self.activityLimit {
                        self.activityLimit += 6
                    } else {
                        Task {
                            await self.history.load(app: self.app, older: true)
                            if !self.history.failed { self.activityLimit += 6 }
                        }
                    }
                } label: {
                    Text(String(localized: "Show more"))
                        .font(OpenClawType.subheadSemiBold)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(self.history.loading)
                .accessibilityIdentifier("Home.ActivityMore")
            }
        }
    }

    @ViewBuilder private func activityRow(_ entry: HomeActivity) -> some View {
        switch entry.source {
        case let .chat(session):
            self.sessionRow(session, activity: entry)
        case let .automation(job):
            Button {
                self.jobID = job.id
            } label: {
                let time = entry.date.formatted(date: .omitted, time: .shortened)
                let agent = self.app.homeAgentID(for: job)
                self.row(
                    agentID: agent,
                    title: job.displayname ?? job.name,
                    subtitle: self.caption("\(entry.outcome) · \(time)", agent: agent))
            }
        }
    }

    private static func activityDay(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(date: .abbreviated, time: .omitted)
    }

    private func sessionRow(_ session: OpenClawChatSessionEntry, activity: HomeActivity? = nil) -> some View {
        let state = activity?.outcome ?? (session.hasActiveRun == true
            ? String(localized: "Working") : String(localized: "Subagent working"))
        let agent = self.agentID(session) ?? self.app.chatAgentId
        let name = self.app.chatAgentDisplayName(for: agent)
        let title = SessionPresentation.title(session)
        return Button {
            self.app.openHomeSession(session)
            self.selectDestination(.chat)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                self.avatar(agent)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: self.caption(state, agent: agent))
                            .font(OpenClawType.captionMedium)
                        Spacer(minLength: 0)
                        if let activity {
                            Text(activity.date, style: .time)
                                .font(OpenClawType.caption)
                                .fixedSize()
                        } else {
                            HStack(spacing: 6) {
                                SessionRowActivityIndicator(mark: .working)
                                if let start = HomeActivity.runStart(for: session) {
                                    Text(start, style: .timer)
                                        .font(OpenClawType.captionMedium)
                                        .monospacedDigit()
                                        .fixedSize()
                                }
                            }
                        }
                    }
                    .foregroundStyle(OpenClawBrand.textSecondary)
                    Text(verbatim: title == name ? String(localized: "Main chat") : title)
                        .font(OpenClawType.subheadSemiBold)
                        .lineLimit(2)
                    if activity == nil, session.hasActiveRun == true {
                        self.progress(session, title: title)
                    } else if let recap = activity?.recap, recap != title {
                        Text(verbatim: recap)
                            .font(OpenClawType.subhead)
                            .foregroundStyle(OpenClawBrand.textSecondary)
                            .lineLimit(3)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .contentShape(Rectangle())
        }
    }

    private func progress(_ session: OpenClawChatSessionEntry, title: String) -> some View {
        let expiry = session.agentStatus.map { Date(timeIntervalSince1970: $0.expiresAt / 1000) }
        return TimelineView(.explicit([Date.now, expiry].compactMap(\.self).sorted())) { context in
            if let detail = ChatSessionSidebarModel.subtitle(
                for: session, workSubtitle: nil, now: context.date.timeIntervalSince1970 * 1000),
                detail != title
            {
                Text(verbatim: detail)
                    .font(OpenClawType.subhead)
                    .foregroundStyle(OpenClawBrand.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(String(localized: "Home"))
                .font(OpenClawType.title1)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            HStack(spacing: 0) {
                Button(action: self.openSearch) {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "Search"))
                .accessibilityIdentifier("Home.Search")
                self.createMenu
            }
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(.top, 8)
    }

    private var createMenu: some View {
        Menu {
            Button("New Chat", systemImage: "square.and.pencil") {
                self.app.requestNewChat()
                self.selectDestination(.chat)
            }
            .disabled(!self.app.isOperatorGatewayConnected)
            Button("New Automation", systemImage: "clock") {
                self.showsCreateAutomation = true
            }
            .disabled(!self.app.hasOperatorAdminScope && !self.app.isLocalChatFixtureEnabled)
            Button("New Agent", systemImage: "person.badge.plus") {
                self.showsCreateAgent = true
            }
        } label: {
            Image(systemName: "plus")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Create")
        .accessibilityIdentifier("Home.CreateMenu")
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
                    let agentID = self.app.homeAgentID(for: job)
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
        return VStack(alignment: .leading, spacing: 10) {
            self.heading(String(localized: "My agents"), count: agents.count)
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

    @ViewBuilder private var automations: some View {
        let jobs = self.model.upcomingHomeJobs(appModel: self.app)
        if !jobs.isEmpty {
            let visible = jobs.prefix(self.showsAllAutomations ? jobs.count : 3)
            VStack(alignment: .leading, spacing: 10) {
                self.heading(String(localized: "Upcoming"), count: jobs.count)
                VStack(spacing: 0) {
                    ForEach(visible, id: \.job.id) { item in
                        let job = item.job
                        let agent = self.app.homeAgentID(for: job)
                        Button {
                            self.jobID = job.id
                        } label: {
                            self.row(
                                agentID: agent,
                                title: job.displayname ?? job.name,
                                subtitle: self.caption(AutomationRunFormat.nextRun(item.nextRun), agent: agent))
                        }
                        .accessibilityIdentifier("Home.Automation.\(job.id)")
                        if job.id != visible.last?.job.id { Divider().padding(.leading, 62) }
                    }
                    if visible.count < jobs.count {
                        SessionFamilyShowMoreButton(leading: 62) { self.showsAllAutomations = true }
                            .font(OpenClawType.subheadSemiBold)
                    }
                }
                .homePanel()
            }
        }
    }

    @ViewBuilder private func avatar(_ agentID: String?) -> some View {
        if let agentID, let agent = self.app.displayAgents.first(where: { $0.id == agentID }) {
            AgentAvatarBadge(agent: agent, size: 36, prominent: true)
        } else {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .frame(width: 36, height: 36)
                .foregroundStyle(OpenClawBrand.textTertiary)
                .accessibilityHidden(true)
        }
    }

    private func row(
        agentID: String?,
        title: String,
        subtitle: String,
        attention: (icon: String, tint: Color)? = nil) -> some View
    {
        HStack(spacing: 12) {
            self.avatar(agentID)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(OpenClawType.subheadSemiBold).lineLimit(2)
                Text(verbatim: subtitle).font(OpenClawType.captionMedium)
                    .foregroundStyle(OpenClawBrand.textSecondary)
            }
            Spacer(minLength: 0)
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
