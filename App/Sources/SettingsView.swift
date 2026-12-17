import SwiftUI
import UniformTypeIdentifiers

@MainActor protocol VoiceControls: AnyObject {
    var microphoneGranted: Bool { get }
    var enabled: Bool { get set }
    func requestMicrophone()
}

@MainActor protocol SpeedControls: AnyObject {
    var speed: Movement { get set }
}

enum Movement { case deliberate, balanced, fast }
enum Risk: CaseIterable { case send, delete, pay, password, unsaved }
enum Restricted: CaseIterable { case passwords, keychain, privacy, terminals }

@MainActor protocol SafetyControls: AnyObject {
    var seconds: Int { get set }
    var pauses: Set<Risk> { get set }
    var allowed: Set<Restricted> { get set }
    var allowedApps: Set<String> { get set }
}

@MainActor @Observable final class PrivacyChoice {
    var wholeScreen = UserDefaults.standard.bool(forKey: "flyhigh.app.wholeScreen") {
        didSet { UserDefaults.standard.set(wholeScreen, forKey: "flyhigh.app.wholeScreen") }
    }
    var app = UserDefaults.standard.string(forKey: "flyhigh.app.application") {
        didSet { UserDefaults.standard.set(app, forKey: "flyhigh.app.application") }
    }
}

@MainActor @Observable final class Shell {
    let shortcut: ShortcutEditor
    let models = Models()
    let privacy = PrivacyChoice()
    let recordingAtLaunch = PermissionReport.current.screenRecording.granted
    var voice: (any VoiceControls)?
    var movement: (any SpeedControls)?
    var safety: (any SafetyControls)?
    var setup = false
    var tab = 0
    var step = 0
    var closeSetup: (() -> Void)?
    var resize: ((CGSize, Bool) -> Void)?
    var windowSize: CGSize {
        setup ? (step == 0 ? ShellResize.welcome : ShellResize.steps) : ShellResize.settings
    }

    init(shortcut: (any ShortcutControlling)?) { self.shortcut = ShortcutEditor(shortcut) }
}

private struct NavigationItem {
    let title: LocalizedStringKey
    let symbol: String
    init(_ title: LocalizedStringKey, _ symbol: String) {
        self.title = title
        self.symbol = symbol
    }
}

struct ShellView: View {
    @Bindable var shell: Shell
    private let tabs = [
        NavigationItem("Models", "square.3.layers.3d"), NavigationItem("Shortcut", "command"),
        NavigationItem("Speed", "speedometer"), NavigationItem("Voice", "mic"),
        NavigationItem("Privacy", "lock"), NavigationItem("Safety", "checkmark.shield"),
        NavigationItem("About", "info.circle")
    ]
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Group {
            if shell.setup {
                SetupView(shell: shell)
            } else {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(tabs[shell.tab].title).font(.system(size: 18, weight: .semibold))
                                .accessibilityAddTraits(.isHeader).padding(.bottom, 8)
                            settings
                        }.padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 32)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.id(shell.tab)
                }
            }
        }
        .background(contrast == .increased ? Color(nsColor: .textBackgroundColor) :
            (scheme == .dark ? Color(red: 0.145, green: 0.149, blue: 0.165) : Color(white: 0.98)))
        .tint(.blue)
        .onChange(of: shell.windowSize) { old, size in
            shell.resize?(size, old != ShellResize.settings && size != ShellResize.settings)
        }
        .onChange(of: shell.setup) { _, setup in
            NSApp.keyWindow?.title = setup ? String(localized: "FlyHigh Setup") : String(localized: "FlyHigh Settings")
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(tabs.indices, id: \.self) { index in
                    let selected = shell.tab == index
                    Button {
                        shell.tab = index
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tabs[index].symbol).frame(width: 17)
                                .foregroundStyle(selected ? Color.blue : .primary).accessibilityHidden(true)
                            Text(tabs[index].title).fontWeight(selected ? .semibold : .regular)
                        }
                        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                        .background(selected ? Color.blue.opacity(contrast == .increased ? 0.42 : 0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        .padding(.top, index == tabs.count - 1 ? 16 : 0)
                }
            }.padding(.horizontal, 15).padding(.top, 56)
        }
        .frame(width: 192)
        .background(scheme == .dark ? Color(red: 0.125, green: 0.13, blue: 0.15) : Color(red: 0.92, green: 0.925, blue: 0.945))
    }

    @ViewBuilder private var settings: some View {
        switch shell.tab {
        case 0: ModelsView(models: shell.models, privacy: shell.privacy)
        case 1: ShortcutView(editor: shell.shortcut)
        case 2:
            Picker("Pointer movement", selection: Binding(get: { shell.movement?.speed ?? .balanced }, set: { shell.movement?.speed = $0 })) {
                Text("Deliberate").tag(Movement.deliberate)
                Text("Balanced").tag(Movement.balanced)
                Text("Fast").tag(Movement.fast)
            }.disabled(shell.movement == nil)
            if shell.movement == nil { Text("Pointer movement isn’t connected yet.") }
        case 3:
            Toggle("On-device dictation", isOn: Binding(get: { shell.voice?.enabled ?? false }, set: { shell.voice?.enabled = $0 }))
                .disabled(shell.voice == nil)
            if shell.voice == nil { Text("Voice input isn’t connected yet.") }
            Destination(models: shell.models, privacy: shell.privacy)
        case 4:
            @Bindable var privacy = shell.privacy
            Picker("Share", selection: $privacy.wholeScreen) {
                Text("One app").tag(false)
                Text("Whole screen").tag(true)
            }
            if !shell.privacy.wholeScreen {
                HStack {
                    Text(shell.privacy.app ?? String(localized: "Choose an app before starting a task."))
                    Spacer()
                    Button("Choose app…") { if let app = chooseApp() { shell.privacy.app = app } }
                }
            }
            Destination(models: shell.models, privacy: shell.privacy)
        case 5: SafetyView(controls: shell.safety)
        default:
            AppMark()
            Text("FlyHigh operates your Mac apps by voice or typing. Free software under the MIT license.")
            Text("macOS 26 · Apple silicon").foregroundStyle(.secondary)
            Button("Run setup again") { shell.step = 0; shell.setup = true }
        }
    }
}

struct AppMark: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 100, height: 100)
            .frame(maxWidth: .infinity).accessibilityHidden(true)
    }
}

struct Heading: View {
    let title: LocalizedStringKey
    var body: some View {
        Text(title).font(.custom("AvenirNext-Bold", size: 26)).tracking(-1).accessibilityAddTraits(.isHeader)
    }
}

@MainActor private func chooseApp() -> String? {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.directoryURL = URL.applicationDirectory
    guard panel.runModal() == .OK, let url = panel.url else { return nil }
    return Bundle(url: url)?.bundleIdentifier
}

private struct SafetyView: View {
    let controls: (any SafetyControls)?
    private let actions: [LocalizedStringKey] = ["Send a message or email", "Delete permanently", "Pay", "Type a password", "Quit or close with unsaved work"]
    private let restrictions: [LocalizedStringKey] = ["Password managers", "Keychain Access", "Privacy & Security", "Terminal apps"]

    var body: some View {
        if controls == nil { Text("Safety isn’t connected yet. These are the defaults.") }
        VStack(alignment: .leading, spacing: 12) {
            Stepper("Pause: \(controls?.seconds ?? 3) seconds", value: Binding(
                get: { controls?.seconds ?? 3 }, set: { controls?.seconds = $0 }
            ), in: 1...Int.max)
            Text("Pause before").bold()
            ForEach(Risk.allCases.indices, id: \.self) { index in
                let risk = Risk.allCases[index]
                Toggle(actions[index], isOn: Binding(get: { controls?.pauses.contains(risk) ?? true }, set: { on in
                    if on { controls?.pauses.insert(risk) } else { controls?.pauses.remove(risk) }
                }))
            }
            Divider()
            Text("Off limits unless allowed").bold()
            ForEach(Restricted.allCases.indices, id: \.self) { index in
                let category = Restricted.allCases[index]
                Toggle(restrictions[index], isOn: Binding(get: { controls?.allowed.contains(category) ?? false }, set: { on in
                    if on { controls?.allowed.insert(category) } else { controls?.allowed.remove(category) }
                }))
            }
            Text("Allowed apps").bold()
            ForEach(controls?.allowedApps.sorted() ?? [], id: \.self) { app in
                HStack {
                    Text(app)
                    Spacer()
                    Button("Remove") { controls?.allowedApps.remove(app) }.accessibilityLabel("Remove \(app)")
                }
            }
            Button("Allow an app…") { if let app = chooseApp() { controls?.allowedApps.insert(app) } }
        }.disabled(controls == nil)
    }
}
