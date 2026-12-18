import Hands
import Safety
import SwiftUI
import UniformTypeIdentifiers

@MainActor protocol VoiceControls: AnyObject {
    var enabled: Bool { get set }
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
    let permissionHelper = PermissionHelper()
    let screenRecording = ScreenRecordingCheck()
    let recordingAtLaunch = PermissionReport.current.screenRecording.granted
    var voice: (any VoiceControls)?
    var hands = HandsSettings(defaults: .standard) {
        didSet { hands.save(to: .standard) }
    }
    var setup = false
    var tab = 0
    var step = 0
    var closeSetup: (() -> Void)?
    /// Setup's sample apps, and who runs a practice task in them.
    let practice = PracticeSample()
    @ObservationIgnored weak var practiceDriver: (any PracticeDriver)?
    var resize: ((CGSize, Bool) -> Void)?
    var windowSize: CGSize {
        setup ? (step == 0 ? ShellResize.welcome : ShellResize.steps) : ShellResize.settings
    }

    init(shortcut: any ShortcutControlling) { self.shortcut = ShortcutEditor(shortcut) }
}

extension Color {
    static let current = Color(red: 72 / 255, green: 65 / 255, blue: 187 / 255)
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
            Picker("Pointer movement", selection: $shell.hands.cursorSpeed) {
                Text("Deliberate").tag(CursorSpeed.deliberate)
                Text("Balanced").tag(CursorSpeed.balanced)
                Text("Fast").tag(CursorSpeed.fast)
            }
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
        case 5: SafetyView()
        default:
            AppMark()
            Text("FlyHigh operates your Mac apps by voice or typing. Free software under the MIT license.")
            Text("macOS 26 · Apple silicon").foregroundStyle(.secondary)
            Button("Run setup again") { shell.step = 0; shell.setup = true }
        }
    }
}

struct AppMark: View {
    // Read the compiled rendition, not a cached generic icon from an earlier build at this URL.
    static let icon = Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) } ?? NSApp.applicationIconImage!

    var body: some View {
        Image(nsImage: Self.icon).resizable().frame(width: 100, height: 100)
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
    @State private var settings = SafetySettings.load()
    @State private var failure: String?

    private func update(_ change: (inout SafetySettings) -> Void) {
        var next = settings
        change(&next)
        do {
            try next.save()
            settings = next
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    private func title(_ pause: SafetySettings.Pause) -> LocalizedStringKey {
        switch pause {
        case .sending: "Send a message or email"
        case .deleting: "Delete permanently"
        case .paying: "Pay"
        case .passwordField: "Type a password"
        case .closingUnsaved: "Quit or close with unsaved work"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Stepper("Pause: \(settings.pauseMilliseconds / 1000) seconds", value: Binding(
                get: { settings.pauseMilliseconds / 1000 },
                set: { seconds in update { $0.pauseMilliseconds = seconds * 1000 } }
            ), in: (SafetySettings.shortestPauseMilliseconds / 1000)...(SafetySettings.longestPauseMilliseconds / 1000))
            Text("Pause before").bold()
            ForEach(SafetySettings.Pause.allCases, id: \.self) { pause in
                Toggle(title(pause), isOn: Binding(
                    get: { settings.isOn(pause) },
                    set: { on in update { $0.turn(pause, on: on) } }
                )).disabled(!pause.canBeTurnedOff)
            }
            Divider()
            Text("Off limits unless allowed").bold()
            Text("Password managers, Keychain Access, all of System Settings and terminal apps.")
                .foregroundStyle(.secondary)
            Text("Allowed apps").bold()
            ForEach(settings.allowedApps.sorted(), id: \.self) { app in
                HStack {
                    Text(app)
                    Spacer()
                    Button("Remove") { update { $0.forget(app: app) } }.accessibilityLabel("Remove \(app)")
                }
            }
            Button("Allow an app…") {
                if let app = chooseApp() { update { $0.allow(app: app) } }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }
    }
}
