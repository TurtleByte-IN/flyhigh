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
                if choice.providerID == .openAI || choice.providerID == .anthropic {
                    if !setup { Divider() }
                    HStack {
                        if !setup { Text("Connect with"); Spacer() }
                        Text("API key").fontWeight(.medium)
                    }
                }
            }.accountGroup(setup: setup)
            if !setup { Text("Account").fontWeight(.semibold).padding(.top, 8) }
            account.accountGroup(setup: setup)
            if !setup { Text("Data sharing").fontWeight(.semibold).padding(.top, 8) }
            Destination(models: models, privacy: privacy)
                .multilineTextAlignment(setup ? .center : .leading)
                .frame(maxWidth: setup ? 464 : .infinity, alignment: setup ? .center : .leading)
        }
        .disabled(models.busy)
        .task(id: choice) {
            localName = choice.providerID == .local ? choice.model : ""
            await models.perform(.load)
        }
        .onDisappear { key = "" }
    }

    private var providerPicker: some View {
        Group {
            Picker("Provider and model", selection: Binding(get: { choice }, set: { next in
                key = ""
                models.select(next)
            })) {
                Text("OpenAI · GPT-6.1 Terra").tag(ModelChoice.terra)
                Text("Anthropic · Claude Haiku 5.5").tag(ModelChoice.haiku)
                Text("Google · Gemini 4 Hydrogen").tag(ModelChoice.hydrogen)
                Text("Local · On this Mac").tag(choice.providerID == .local ? choice : ModelChoice(.local, model: ""))
                if choice.providerID != .local && !ModelChoice.suggested.contains(choice) {
                    Text(choice.model).tag(choice)
                }
            }
            .font(setup ? .system(size: 24, weight: .semibold) : .body)
            .labelsHidden()
        }
    }

    private var account: some View {
        VStack(alignment: setup ? .center : .leading, spacing: 12) {
            if choice.providerID == .local {
                Text(models.settings.localBaseURL).textSelection(.enabled)
                HStack {
                    TextField("Local model name", text: $localName)
                    Button("Use model") { models.select(ModelChoice(.local, model: trimmedName)) }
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
            } else {
                HStack {
                    SecureField("Paste API key", text: $key)
                    Button("Verify and save") {
                        let secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
                        key = ""
                        Task { await models.perform(.save(secret)) }
                    }.buttonStyle(.borderedProminent).disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
        VStack(alignment: .leading, spacing: 8) {
            if privacy.wholeScreen {
                Text("During a task, your request and pictures of the whole screen go directly to \(recipient).")
            } else {
                Text("During a task, your request and pictures of the selected app only go directly to \(recipient).")
            }
            if models.settings.choice.providerID == .openAI && models.settings.continuesFromStoredResponse {
                Text("OpenAI stores requests to continue the task.")
            }
            Text("No FlyHigh server. FlyHigh charges nothing. Your provider may bill you separately.")
        }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
