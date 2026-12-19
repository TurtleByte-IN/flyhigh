import Model
import SwiftUI

struct ModelsView: View {
    let models: Models
    let privacy: PrivacyChoice
    var setup = false
    @Environment(\.colorScheme) private var scheme
    @State private var key = ""
    @State private var localName = ""
    @State private var removing = false
    @State private var catalog: [ChatGPTPlanModel] = []
    @State private var catalogError: ModelError?
    @State private var notice: LocalizedStringKey?
    @State private var welcome = false
    @State private var signingOut = false
    @State private var retry = 0
    @AppStorage("flyhigh.model.planWelcomeSeen") private var welcomeSeen = false
    private let plan = ChatGPTPlan.shared
    private var claude: Bool { choice == .haiku || choice == .haikuThroughClaudeCode }
    private var openAI: Bool { choice.providerID == .openAI && choice.engine == .turnBased }
    private var selection: ModelChoice { choice == .haikuThroughClaudeCode ? .haiku : choice }
    private var choice: ModelChoice { models.settings.choice }

    var body: some View {
        VStack(alignment: setup ? .center : .leading, spacing: setup ? 12 : 16) {
            VStack(spacing: 10) {
                HStack {
                    if !setup { Text("Provider and model"); Spacer() }
                    providerPicker
                }
                let offersPlan = openAI || claude
                if setup && choice.providerID == .local {
                    Text(models.settings.localBaseURL).textSelection(.enabled).lineLimit(1).frame(height: 31)
                } else if setup || offersPlan {
                    if !setup { Divider() }
                    HStack {
                        if !setup { Text("Connect with"); Spacer() }
                        HStack(spacing: 2) {
                            method(claude ? "Claude through Claude Code" : "Sign in with ChatGPT", plan: true)
                            method("Paste API key", plan: false)
                        }
                        .padding(2)
                        .background(SetupInk(scheme).soft, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityElement(children: .contain).accessibilityLabel("Connection method")
                    }
                    .frame(minHeight: setup ? 31 : nil)
                    .opacity(offersPlan ? 1 : 0)
                    .accessibilityHidden(!offersPlan)
                    .allowsHitTesting(offersPlan)
                }
            }.accountGroup(setup: setup)
            if claude { Text("Claude Code is slower than an API key.").foregroundStyle(.secondary) }
            if choice.isExperimental { Text("Experimental").foregroundStyle(.secondary) }
            if !setup { Text("Account").fontWeight(.semibold).padding(.top, 8) }
            account
                .frame(maxWidth: .infinity, minHeight: setup ? 130 : nil, alignment: .topLeading)
                .accountGroup(setup: setup)
            if !setup { Text("Data sharing").fontWeight(.semibold).padding(.top, 8) }
            Destination(models: models, privacy: privacy, setup: setup)
                .multilineTextAlignment(setup ? .center : .leading)
                .frame(maxWidth: setup ? 464 : .infinity,
                       alignment: setup ? .top : .topLeading)
        }
        .disabled(models.busy || signingOut)
        .task(id: models.settings) {
            key = ""
            localName = choice.providerID == .local ? choice.model : ""
            await models.perform(.load)
            guard openAI, !Task.isCancelled else { return }
            for await state in plan.states() {
                guard !Task.isCancelled else { return }
                models.receive(state)
                if models.usesChat, models.ready, !welcomeSeen {
                    welcome = true
                    welcomeSeen = true
                }
            }
        }
        .task(id: CatalogRequest(account: planAccount, retry: retry)) {
            catalog = []
            catalogError = nil
            if let account = planAccount, account.allowsPlanUsage { await loadCatalog() }
        }
        .sheet(isPresented: $welcome) {
            VStack(spacing: 14) {
                Text("You’re using your ChatGPT plan").font(.title2.bold())
                Text("Eligible AI requests in FlyHigh use your ChatGPT plan or credits. Manage usage and limits in ChatGPT settings.")
                    .multilineTextAlignment(.center)
                Button("Got it") { welcome = false }.keyboardShortcut(.defaultAction)
            }.padding(28).frame(width: 390)
        }
        .onDisappear { key = "" }
    }

    private struct CatalogRequest: Equatable {
        // A request belongs to one sign-in, not just the provider selected in the menu.
        let account: ChatGPTAccount?
        let retry: Int
    }

    private var planAccount: ChatGPTAccount? {
        if models.usesChat, case .signedIn(let account) = models.chat { account } else { nil }
    }

    private var choices: [ModelChoice] { models.offered(planModels: catalog) }

    private func loadCatalog() async {
        do {
            let entries = try await plan.models()
            guard !Task.isCancelled, models.usesChat else { return }
            guard let first = entries.first else {
                catalogError = .planUnavailable("")
                return
            }
            catalog = entries
            if !entries.contains(where: { $0.id == choice.model }) {
                models.select(ModelChoice(.openAI, model: first.id))
            }
        } catch {
            if !Task.isCancelled { catalogError = error }
        }
    }

    private func changeRoute(_ usingPlan: Bool) {
        notice = nil
        key = ""
        models.connect(usingPlan: usingPlan)
    }

    private func signIn() {
        if !models.usesChat { changeRoute(true) }
        guard models.usesChat else { return }
        notice = nil
        plan.startSignIn()
    }

    private func signOut() async {
        signingOut = true
        defer { signingOut = false }
        switch await plan.signOut() {
        case .signedOut: notice = nil
        case .signedOutLocallyOnly: notice = "Signed out on this Mac. Disconnect FlyHigh in ChatGPT settings too."
        case .keychainRefused: notice = "Couldn’t remove the sign-in from Keychain. Try signing out again."
        }
    }

    private func method(_ label: LocalizedStringKey, plan: Bool) -> some View {
        let selected = models.usesPlan == plan
        return Button { changeRoute(plan) } label: {
            Text(label).fontWeight(selected ? .semibold : .regular)
                .padding(.horizontal, 16).frame(minHeight: 27)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(scheme == .dark ? Color(white: 0.4) : .white)
                            .shadow(color: .black.opacity(0.14), radius: 1, y: 1)
                    }
                }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
        .accessibilityIdentifier(plan ? "connect-plan" : "connect-key")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var planInfo: some View {
        VStack(alignment: setup ? .center : .leading, spacing: 4) {
            Text("Use your ChatGPT plan").font(.system(size: setup ? 16 : 13, weight: .semibold))
            Text("Eligible requests use your plan or credits. FlyHigh can’t access your chat history. [Learn more](https://help.openai.com/)")
                .foregroundStyle(.secondary).multilineTextAlignment(setup ? .center : .leading)
        }.frame(maxWidth: setup ? 400 : .infinity, alignment: setup ? .center : .leading)
    }

    private var continueButton: some View {
        Button(action: signIn) {
            HStack(spacing: 9) {
                Image("ChatGPT").resizable().frame(width: 21, height: 21).accessibilityHidden(true)
                Text("Continue with ChatGPT").font(.system(size: 14, weight: .semibold))
            }
            .padding(.horizontal, 20).frame(minHeight: 44)
            .foregroundStyle(scheme == .dark ? Color.black : .white)
            .background(scheme == .dark ? Color.white : .black, in: Capsule())
        }.buttonStyle(.plain).frame(maxWidth: .infinity)
        .accessibilityLabel("Continue with ChatGPT")
        .accessibilityIdentifier("chat-continue")
    }

    @ViewBuilder private var chatPanel: some View {
        switch models.chat {
        case .signingIn:
            HStack {
                VStack(alignment: .leading) {
                    Text("Waiting for ChatGPT…").bold()
                    Text("Browser open. Finish signing in there.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { plan.cancelSignIn() }.keyboardShortcut(.cancelAction)
            }
        case .signedIn(let account):
            HStack {
                VStack(alignment: .leading) {
                    Text("ChatGPT plan").bold()
                    if let name = account.email ?? account.name {
                        Text(verbatim: name).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Sign out") { Task { await signOut() } }
            }
            if !account.allowsPlanUsage || catalogError == .planSignInNeeded {
                Text("Sign in again to allow ChatGPT plan usage.")
                continueButton
            } else if catalogError != nil && catalogError != .planUsageLimitReached {
                HStack {
                    Text("Couldn’t load your model catalog.").bold()
                    Spacer()
                    Button("Retry") { retry += 1 }.buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    VStack(alignment: .leading) {
                        Text("Using ChatGPT plan").bold()
                        if catalogError == .planUsageLimitReached {
                            Text("ChatGPT usage limit reached").bold()
                            Text("Check your plan limit or FlyHigh’s app limit in ChatGPT settings.")
                        } else {
                            Text("Figures unavailable here. See ChatGPT for details.").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    let usage = Link("Manage usage ↗", destination: ChatGPTPlan.usageSettingsURL).fixedSize()
                    if catalogError == .planUsageLimitReached { usage.buttonStyle(.borderedProminent) }
                    else { usage }
                }
            }
        case .failed(.declined):
            planInfo
            Text("Permission declined. No account connected.").bold()
            continueButton
        case .failed:
            planInfo
            HStack {
                Text("Sign-in failed. No account connected.").bold()
                Spacer()
                Button("Retry", action: signIn).buttonStyle(.borderedProminent)
            }
        case .signedOut:
            planInfo
            continueButton
        }
    }

    @ViewBuilder private var codePanel: some View {
        if let state = models.code {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    switch state {
                    case .notInstalled:
                        Text("Claude Code not installed").bold()
                        Link("Anthropic setup ↗", destination: ClaudeCode.installPage)
                        Text("Install Claude Code for macOS, then check again.")
                    case .outdated(_, let version):
                        Text("Claude Code is outdated").bold()
                        Text("Version \(version) or later required. Update, then check again.")
                        Link("Anthropic setup ↗", destination: ClaudeCode.installPage)
                    case .signedOut:
                        Text("Installed · Signed out").bold()
                        Text("In Terminal, run \(ClaudeCode.signInCommand), then check again.").textSelection(.enabled)
                    case .ready:
                        Text("Claude Code is ready").bold()
                        Text("Signed in separately in Claude Code.")
                    }
                    Text("FlyHigh can’t access your Claude credentials.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check again") { Task { await models.perform(.load) } }
            }
            HStack {
                Text("Time to first action").bold()
                Spacer()
                if let time = RouteSpeed.measured(for: choice) {
                    Text("\(Int(time.firstCommandMilliseconds.rounded())) ms")
                } else { Text("Not measured") }
            }
        }
    }

    /// `marked` adds the Experimental label; the closed menu leaves it to the line below it.
    private func title(_ model: ModelChoice, marked: Bool = true) -> Text {
        switch model {
        case .terra: Text("OpenAI · GPT-6.1 Terra")
        case .haiku, .haikuThroughClaudeCode: Text("Anthropic · Claude Haiku 5.5")
        case .hydrogen: Text("Google · Gemini 4 Hydrogen")
        case .realtime: Text("OpenAI · GPT-Realtime-2.1")
        case .geminiLive: marked ? Text("Google · Gemini Live 1 (Experimental)") : Text("Google · Gemini Live 1")
        default:
            if model.providerID == .local { Text("Local · On this Mac") }
            else if let entry = catalog.first(where: { $0.id == model.model }) { Text("OpenAI · \(entry.displayName)") }
            else { Text(verbatim: model.model) }
        }
    }

    private var providerPicker: some View {
        Menu {
            Picker("Provider and model", selection: Binding(get: { selection }, set: { next in
                notice = nil
                models.select(next)
            })) {
                ForEach(choices, id: \.self) { model in
                    title(model).tag(model)
                }
                let local = choice.providerID == .local ? choice : ModelChoice(.local, model: "")
                title(local).tag(local)
                if choice.providerID != .local && !choices.contains(selection) && catalog.isEmpty {
                    title(selection).tag(selection)
                }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                title(choice, marked: false).lineLimit(1).minimumScaleFactor(0.8)
                    .font(setup ? .system(size: 24, weight: .semibold) : .body)
                    .frame(maxWidth: .infinity, alignment: setup ? .center : .leading)
                Image(systemName: setup ? "chevron.down" : "chevron.up.chevron.down")
                    .accessibilityHidden(true)
            }
            .frame(width: setup ? 356 : 220, height: setup ? 36 : 22)
            .foregroundStyle(setup ? SetupInk(scheme).text : Color.primary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .accessibilityLabel("Provider and model").accessibilityValue(title(choice))
        .accessibilityIdentifier("model-menu")
    }

    private var account: some View {
        VStack(alignment: setup ? .center : .leading, spacing: 12) {
            if models.usesChat {
                chatPanel
            } else if choice.isSlowerRoute {
                codePanel
            } else if choice.providerID == .local {
                if !setup { Text(models.settings.localBaseURL).textSelection(.enabled) }
                HStack {
                    TextField("Local model name", text: $localName)
                        .modelField(scheme)
                    Button("Use model") { models.select(ModelChoice(.local, model: trimmedName)) }
                        .buttonStyle(FormActionStyle(.key))
                        .disabled(trimmedName.isEmpty || trimmedName == choice.model)
                }
            } else if models.ready {
                HStack {
                    Label("API key saved in Keychain", systemImage: "checkmark.circle")
                    Spacer()
                    Button("Remove key…") { removing = true }
                        .confirmationDialog("Remove this provider’s key from Keychain?", isPresented: $removing) {
                            Button("Remove key", role: .destructive) { Task { await models.perform(.remove) } }
                        }
                }
                if openAI && !setup && models.chat == .signedOut {
                    Divider()
                    planInfo
                    Text("Switch to ChatGPT instead of using your API key.").foregroundStyle(.secondary)
                    continueButton
                }
            } else {
                HStack {
                    SecureField("Paste API key", text: $key)
                        .modelField(scheme)
                    Button("Use key") {
                        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        key = ""
                        Task { await models.perform(.save(secret)) }
                    }.buttonStyle(FormActionStyle(.key))
                        .accessibilityIdentifier("verify-key")
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("Verification sends only the key to the provider. Keys are saved in your login Keychain.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let notice { Text(notice).foregroundStyle(.red) }
            if models.busy { ProgressView("Checking…").controlSize(.small) }
            if case .failed(let message) = models.status {
                Text(message).foregroundStyle(.red)
                Button("Check again") { Task { await models.perform(.load) } }
            }
        }
    }

    private var trimmedName: String { localName.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private extension View {
    func modelField(_ scheme: ColorScheme) -> some View {
        let ink = SetupInk(scheme)
        return textFieldStyle(.plain)
            .padding(.horizontal, 12).frame(height: 28)
            .foregroundStyle(ink.text)
            .background(ink.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(ink.line))
            .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
    }

    @ViewBuilder func accountGroup(setup: Bool) -> some View {
        if setup {
            self
        } else {
            padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.1)))
        }
    }
}

struct Destination: View {
    let models: Models
    let privacy: PrivacyChoice
    var setup = false
    private var choiceIsLocal: Bool { models.settings.choice.providerID == .local }
    private var scope: String {
        privacy.wholeScreen ? String(localized: "whole screen") : String(localized: "selected app only")
    }
    private var recipient: String {
        switch models.settings.choice.providerID {
        case .openAI: "OpenAI"
        case .google: "Google"
        case .anthropic, .claudeCode: "Anthropic"
        case .local: models.settings.localBaseURL
        case nil: models.settings.choice.provider
        }
    }
    var body: some View {
        VStack(alignment: setup ? .center : .leading, spacing: 8) {
            Group {
                if choiceIsLocal {
                    Text("Requests and screenshots (\(scope)) go to \(recipient).")
                } else if models.usesChat {
                    Text("Typed or transcribed requests and screenshots (\(scope)) go directly to OpenAI using your ChatGPT plan.")
                } else if models.settings.choice.isSlowerRoute {
                    Text("Typed or transcribed requests and screenshots (\(scope)) go directly to Anthropic through Claude Code installed on this Mac.")
                } else {
                    Text("Typed or transcribed requests and screenshots (\(scope)) go directly to \(recipient) using your API key.")
                }
            }
            .frame(maxWidth: setup ? 464 : .infinity, alignment: setup ? .center : .leading)
            let stored = !models.usesChat && models.settings.choice.providerID == .openAI && models.settings.continuesFromStoredResponse
            if stored {
                Text("OpenAI stores requests to continue the task.")
            }
            Text("No FlyHigh server. FlyHigh charges nothing.")
            if !models.usesPlan && !choiceIsLocal { Text("API keys are billed separately by \(recipient).") }
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
