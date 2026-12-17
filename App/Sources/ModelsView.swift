import Model
import SwiftUI

@MainActor @Observable final class Models {
    enum Status { case checking, empty, ready, failed(String) }
    private(set) var settings = ModelSettings.load()
    private(set) var status = Status.empty
    private let store: any ModelKeyStore = KeychainKeyStore()
    var ready: Bool { if case .ready = status { true } else { false } }
    var busy: Bool { if case .checking = status { true } else { false } }

    func select(_ choice: ModelChoice) {
        var next = settings
        next.choice = choice
        do {
            try next.save()
            status = .empty
            settings = next
        } catch { status = .failed(String(localized: "Couldn’t save the model.")) }
    }

    enum Operation { case load, save(String), remove }
    func perform(_ operation: Operation) async {
        guard !busy else { return }
        let choice = settings.choice
        if choice.providerID == .local {
            status = choice.model.isEmpty ? .empty : .ready
            return
        }
        status = .checking
        if case .save(let key) = operation {
            switch await KeyCheck.check(key, for: choice, settings: settings) {
            case .works: break
            case .refused: status = .failed(String(localized: "The provider rejected that key.")); return
            case .unknown: status = .failed(String(localized: "Couldn’t verify the key. Check your connection.")); return
            }
        }
        do {
            let saved = try await Task.detached { [store] in
                switch operation {
                case .load: return try store.read(provider: choice.provider) != nil
                case .save(let key): try store.save(key, provider: choice.provider); return true
                case .remove: try store.delete(provider: choice.provider); return false
                }
            }.value
            status = saved ? .ready : .empty
        } catch { status = .failed(String(localized: "Couldn’t access the login Keychain.")) }
    }
}

struct ModelsView: View {
    let models: Models
    let privacy: PrivacyChoice
    var setup = false
    @Environment(\.colorScheme) private var scheme
    @State private var key = ""
    @State private var localName = ""
    @State private var removing = false
    private var choice: ModelChoice { models.settings.choice }

    var body: some View {
        VStack(alignment: setup ? .center : .leading, spacing: setup ? 12 : 16) {
            VStack(spacing: 10) {
                HStack {
                    if !setup { Text("Provider and model"); Spacer() }
                    providerPicker
                }
                let usesKey = choice.providerID == .openAI || choice.providerID == .anthropic
                if setup && choice.providerID == .local {
                    Text(models.settings.localBaseURL).textSelection(.enabled).lineLimit(1).frame(height: 31)
                } else if setup || usesKey {
                    if !setup { Divider() }
                    HStack {
                        if !setup { Text("Connect with"); Spacer() }
                        Text("API key").fontWeight(.medium)
                    }
                    .frame(minHeight: setup ? 31 : nil)
                    .opacity(usesKey ? 1 : 0)
                    .accessibilityHidden(!usesKey)
                }
            }.accountGroup(setup: setup)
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
        .disabled(models.busy)
        .task(id: choice) {
            localName = choice.providerID == .local ? choice.model : ""
            await models.perform(.load)
        }
        .onDisappear { key = "" }
    }

    private func title(_ model: ModelChoice) -> Text {
        switch model {
        case .terra: Text("OpenAI · GPT-6.1 Terra")
        case .haiku: Text("Anthropic · Claude Haiku 5.5")
        case .hydrogen: Text("Google · Gemini 4 Hydrogen")
        default: model.providerID == .local ? Text("Local · On this Mac") : Text(verbatim: model.model)
        }
    }

    private var providerPicker: some View {
        Menu {
            Picker("Provider and model", selection: Binding(get: { choice }, set: { next in
                key = ""
                models.select(next)
            })) {
                ForEach(ModelChoice.suggested, id: \.self) { model in
                    title(model).tag(model)
                }
                let local = choice.providerID == .local ? choice : ModelChoice(.local, model: "")
                title(local).tag(local)
                if choice.providerID != .local && !ModelChoice.suggested.contains(choice) {
                    title(choice).tag(choice)
                }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 8) {
                title(choice).lineLimit(1).minimumScaleFactor(0.8)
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
    }

    private var account: some View {
        VStack(alignment: setup ? .center : .leading, spacing: 12) {
            if choice.providerID == .local {
                if !setup { Text(models.settings.localBaseURL).textSelection(.enabled) }
                HStack {
                    TextField("Local model name", text: $localName)
                    Button("Use model") { models.select(ModelChoice(.local, model: trimmedName)) }
                        .disabled(trimmedName.isEmpty || trimmedName == choice.model)
                        .frame(minWidth: setup ? 119 : nil, minHeight: setup ? 28 : nil)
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
            } else {
                HStack {
                    SecureField("Paste API key", text: $key)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12).frame(height: 28)
                        .foregroundStyle(setup ? SetupInk(scheme).text : Color.primary)
                        .background(setup ? SetupInk(scheme).paper : Color(nsColor: .windowBackgroundColor).mix(with: .primary, by: 0.05),
                                    in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)))
                    Button("Verify and save") {
                        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        key = ""
                        Task { await models.perform(.save(secret)) }
                    }.buttonStyle(FormActionStyle(setup: setup))
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text("Verification sends only the key to the provider. Keys are saved in your login Keychain.")
                    .font(.callout).foregroundStyle(.secondary)
            }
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
    private var recipient: String {
        switch models.settings.choice.providerID {
        case .openAI: "OpenAI"
        case .google: "Google"
        case .anthropic: "Anthropic"
        case .local: models.settings.localBaseURL
        case nil: models.settings.choice.provider
        }
    }
    var body: some View {
        VStack(alignment: setup ? .center : .leading, spacing: 8) {
            Group {
                if privacy.wholeScreen {
                    Text("During a task, your request and pictures of the whole screen go directly to \(recipient).")
                } else {
                    Text("During a task, your request and pictures of the selected app only go directly to \(recipient).")
                }
            }
            .frame(maxWidth: setup ? 350 : .infinity, alignment: setup ? .center : .leading)
            let stored = models.settings.choice.providerID == .openAI && models.settings.continuesFromStoredResponse
            if setup || stored {
                Text("OpenAI stores requests to continue the task.")
                    .opacity(stored ? 1 : 0).accessibilityHidden(!stored)
            }
            Text("No FlyHigh server. FlyHigh charges nothing. Your provider may bill you separately.")
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
