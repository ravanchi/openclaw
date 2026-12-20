import OpenClawKit
import SwiftUI

/// Dashboard pages share the Settings hub's authority gate, bridge, and native fallback.
struct DashboardPageScreen: View {
    @Environment(NodeAppModel.self) private var appModel
    @Environment(AppAppearanceModel.self) private var appearanceModel
    @Environment(GatewayConnectionController.self) private var gatewayController
    @State private var embeddedRoute: SettingsRoute?
    @State private var navigationPath: [SettingsRoute] = []
    @State private var embedCompatibility = DashboardEmbedCompatibility()
    let path: String
    let title: String
    var embeddedInStack = false
    var queryItems: [URLQueryItem] = []
    var headerSidebarAction: OpenClawSidebarHeaderAction?
    var onClose: (() -> Void)?
    var onRouteChange: ((SettingsRoute?) -> Void)?
    var onApprovalNotificationsRoute: ((String?) -> Void)?

    var body: some View {
        if self.embeddedInStack {
            self.root
                .navigationDestination(item: self.$embeddedRoute) { route in
                    self.settings(route)
                }
        } else {
            self.standalone
        }
    }

    private func open(_ route: SettingsRoute) {
        if self.embeddedInStack {
            self.embeddedRoute = route
        } else {
            self.navigationPath.append(route)
        }
    }

    private func settings(_ route: SettingsRoute) -> some View {
        SettingsProTab(
            directRoute: route,
            registersNavigationDestinations: self.embeddedInStack,
            onApprovalNotificationsRoute: self.onApprovalNotificationsRoute)
    }

    private var standalone: some View {
        NavigationStack(path: self.$navigationPath) {
            self.root
                .toolbar {
                    if let onClose {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(action: onClose) {
                                Text("Done")
                                    .font(OpenClawType.subheadSemiBold)
                            }
                            .accessibilityIdentifier("DashboardPage.Close")
                        }
                    }
                }
                .navigationDestination(for: SettingsRoute.self) { route in
                    self.settings(route)
                }
        }
        .onChange(of: self.navigationPath) { _, path in
            self.onRouteChange?(path.last)
        }
    }

    @ViewBuilder private var root: some View {
        let config = self.appModel.activeGatewayConnectConfig
        if SettingsHubScreen.usesDashboard(
            isOperatorConnected: self.appModel.isOperatorGatewayConnected,
            hasOperatorAdminScope: self.appModel.hasOperatorAdminScope,
            isDemoMode: self.appModel.isAppleReviewDemoModeEnabled,
            isScreenshotMode: ProcessInfo.processInfo.arguments.contains("--openclaw-screenshot-mode")),
            let url = AuthenticatedControlUI.pageURL(config: config, path: self.path, queryItems: self.queryItems)
        {
            EmbeddedDashboardContent(
                appModel: self.appModel,
                appearanceModel: self.appearanceModel,
                gatewayController: self.gatewayController,
                url: url,
                config: config,
                openPanel: { panel in
                    if let route = SettingsHubScreen.route(for: panel) {
                        self.open(route)
                    }
                },
                embedCompatibility: self.embedCompatibility,
                openGateway: { self.open(.gateway) })
                .navigationTitle(self.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if let headerSidebarAction {
                        OpenClawSidebarToolbarItem(action: headerSidebarAction, placement: .topBarLeading)
                    }
                }
        } else {
            // Without a Dashboard (offline, or no admin scope), the page opens the native Connection screen.
            SettingsProTab(
                directRoute: .gateway,
                registersNavigationDestinations: self.embeddedInStack,
                headerSidebarAction: self.headerSidebarAction,
                onApprovalNotificationsRoute: self.onApprovalNotificationsRoute)
        }
    }
}
