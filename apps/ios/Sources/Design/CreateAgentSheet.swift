import OpenClawChatUI
import OpenClawKit
import OpenClawProtocol
import SwiftUI

struct CreateAgentSheet: View {
    @Environment(NodeAppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var agentID = "bot-\(UUID().uuidString.lowercased())"
    @State private var name = ""
    @State private var emoji: String?
    @State private var model: String?
    @State private var models: [OpenClawChatModelChoice] = []
    @State private var route: GatewayNodeSessionRoute?
    @State private var unavailable: String?
    @State private var failure: String?
    @State private var creating = false
    @State private var onboardingFailure: String?
    let openChat: () -> Void

    private var trimmedName: String {
        self.name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let unavailable {
                    ContentUnavailableView {
                        Label("Can’t create an agent", systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(OpenClawType.title3SemiBold)
                    } description: {
                        Text(verbatim: unavailable).font(OpenClawType.subhead)
                    }
                } else if self.route != nil || self.app.isScreenshotFixtureModeEnabled {
                    self.form
                } else {
                    ProgressView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Text("New agent").font(OpenClawType.headlineBold)
                }
                OpenClawSheetCloseItem(identifier: "CreateAgent.Close") { self.dismiss() }
            }
            .disabled(self.creating)
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(self.creating)
        .task { await self.prepare() }
        .onChange(of: self.app.operatorAuthorityGeneration) { _, _ in self.dismiss() }
        .alert("Agent created", isPresented: Binding(
            get: { self.onboardingFailure != nil },
            set: { if !$0 { self.onboardingFailure = nil } }))
        {
            Button("Open chat") { self.finish() }
        } message: {
            Text(verbatim: self.onboardingFailure ?? "")
        }
    }

    private var form: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Menu {
                        Picker("Avatar", selection: self.$emoji) {
                            Text("Initials").tag(String?.none)
                            ForEach(["🤖", "🦊", "🦉", "🐙", "🔬", "🎨", "💻", "🚀"], id: \.self) { icon in
                                Text(verbatim: icon).tag(Optional(icon))
                            }
                        }
                    } label: {
                        Text(verbatim: self.emoji ?? (self.trimmedName.isEmpty ? "🤖" :
                                AgentIdentityPresentation.badge(avatarText: nil, displayName: self.trimmedName)))
                            .font(OpenClawType.title3SemiBold)
                            .foregroundStyle(OpenClawBrand.textStrong)
                            .frame(width: 52, height: 52)
                            .background(OpenClawBrand.selection, in: Circle())
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "pencil.circle.fill")
                                    .font(OpenClawType.headline)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(OpenClawBrand.canvas, OpenClawBrand.textStrong)
                            }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Avatar")
                    .accessibilityIdentifier("CreateAgent.Avatar")
                    TextField("Agent name", text: self.$name)
                        .font(OpenClawType.body)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("CreateAgent.Name")
                }
                Picker(selection: self.$model) {
                    Text("Gateway default").tag(String?.none)
                    ForEach(self.models, id: \.selectionID) { choice in
                        Text(verbatim: choice.displayLabel).tag(Optional(choice.selectionID))
                    }
                } label: {
                    Text("Model").font(OpenClawType.body)
                }
                .font(OpenClawType.body)
                .pickerStyle(.navigationLink)
                .disabled(self.models.isEmpty)
            } footer: {
                Text("You’ll finish setting up your agent in chat.").font(OpenClawType.footnote)
            }
            Section {
                Button {
                    self.creating = true
                    Task { await self.create() }
                } label: {
                    Group {
                        if self.creating {
                            ProgressView()
                        } else {
                            Text("Create agent")
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 40)
                }
                .openClawGlassButton(prominent: true)
                .disabled(self.trimmedName.isEmpty || self.creating)
                .accessibilityIdentifier("CreateAgent.Submit")
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                if let failure {
                    Text(verbatim: failure).font(OpenClawType.footnote).foregroundStyle(OpenClawBrand.danger)
                }
            }
        }
    }

    private func prepare() async {
        let gateway = self.app.operatorSession
        let choices: [OpenClawChatModelChoice]
        if self.app.isScreenshotFixtureModeEnabled {
            choices = await (try? LocalFixtureChatTransport(fixture: .appScreenshots).listModels(agentID: nil)) ?? []
        } else {
            guard let id = self.app.chatTranscriptCacheGatewayID,
                  let route = await gateway.currentRoute(ifGatewayID: id)
            else {
                self.unavailable = String(localized: "Connect to your Gateway to create an agent.")
                return
            }
            guard await gateway.currentOperatorScopes(ifCurrentRoute: route)?.contains("operator.admin") == true else {
                self.unavailable = String(localized: "Creating agents requires Gateway administrator access.")
                return
            }
            guard await gateway.supportsServerMethod("agents.create", ifCurrentRoute: route) == true else {
                self.unavailable = String(localized: "This Gateway doesn’t support creating agents.")
                return
            }
            self.route = route
            guard let data = try? await gateway.request(
                OpenClawChatGatewayRequests.modelsList(agentID: nil), ifCurrentRoute: route),
                let decoded = try? OpenClawChatGatewayPayloadCodec.decodeModelChoices(data) else { return }
            choices = decoded
        }
        self.models = choices.filter { $0.available != false && $0.manualSelectionAllowed != false }
    }

    private func create() async {
        defer { self.creating = false }
        self.failure = nil
        let name = self.trimmedName
        guard !name.isEmpty else { return }
        if self.app.isScreenshotFixtureModeEnabled {
            self.app.gatewayAgents.append(AgentSummary(
                id: self.agentID, name: name, identity: self.emoji.map { ["emoji": AnyCodable($0)] }))
            self.finish()
            return
        }
        guard let route else { return }
        let gateway = self.app.operatorSession
        let generation = self.app.operatorAuthorityGeneration
        var params: [String: OpenClawProtocol.AnyCodable] = [
            "name": .init(name), "agentId": .init(self.agentID), "onboarding": .init(true),
            "locale": .init(Locale.current.identifier(.bcp47)),
        ]
        if let emoji { params["emoji"] = .init(emoji) }
        if let model { params["model"] = .init(model) }
        do {
            let data = try await gateway.request(
                method: "agents.create", params: params, timeoutMs: 60000, ifCurrentRoute: route)
            let result = try JSONDecoder().decode(CreationResult.self, from: data)
            guard result.ok, result.agentId == self.agentID else { throw CancellationError() }
            await self.app.refreshAgentsFromGateway { self.app.operatorAuthorityGeneration == generation }
            guard self.app.operatorAuthorityGeneration == generation,
                  await gateway.currentRoute() == route else { throw CancellationError() }
            if result.onboarding?.status == "error" {
                self.onboardingFailure = result.onboarding?
                    .error ?? String(localized: "Setup didn’t start automatically.")
            } else {
                self.finish()
            }
        } catch let error as GatewayResponseError {
            self.failure = error.message
        } catch {
            self.unavailable = String(
                localized: "Creation couldn’t be confirmed. Check the agent list before trying again.")
        }
    }

    private func finish() {
        self.app.openAgentChat(self.agentID)
        self.dismiss()
        self.openChat()
    }

    private struct CreationResult: Decodable {
        struct Onboarding: Decodable {
            let status: String
            let error: String?
        }

        let ok: Bool
        let agentId: String
        let onboarding: Onboarding?
    }
}
