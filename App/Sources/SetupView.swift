import Hearing
import SwiftUI

struct SetupView: View {
    @Bindable var shell: Shell
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var report = PermissionReport.current
    @State private var restartError: String?
    @State private var practice = 0
    @State private var completed: Set<Int> = []
    private var access: SetupAccess {
        SetupAccess(recordingAtLaunch: shell.recordingAtLaunch, recording: report.screenRecording.granted,
                    accessibility: report.accessibility.granted)
    }
    private var eligible: Bool {
        switch shell.step {
        case 1: access.ready
        case 2: shell.models.ready
        case 3: !shell.shortcut.recording && shell.shortcut.conflicts.isEmpty
        default: true
        }
    }
    private var nextTitle: LocalizedStringKey {
        switch shell.step {
        case 0: "Get started"
        case 2: "Next"
        case 5: "Open FlyHigh →"
        default: "Continue"
        }
    }

    @State private var forward = true

    private func advance(_ direction: Int) {
        forward = direction > 0
        if shell.step == 1 { shell.permissionHelper.close() }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { shell.step += direction }
    }

    var body: some View {
        ZStack {
            page.id(shell.step)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(x: forward ? 42 : -42))
                        .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.4).delay(0.16)),
                    removal: .opacity.combined(with: .offset(x: forward ? -28 : 28))
                        .animation(.easeIn(duration: 0.22))))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { SetupGlass() }
        .clipped()
        .onDisappear { shell.permissionHelper.close() }
    }

    private var page: some View {
        VStack(spacing: 0) {
            if shell.step == 0 {
                illustration
                VStack(spacing: 12) {
                    Heading(title: "Welcome to FlyHigh")
                    Text("Speak or type to work in your Mac apps. Try a task safely in a sample app.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    next
                }.frame(maxWidth: 430, maxHeight: .infinity)
            } else {
                if shell.step != 2 {
                    HStack {
                        Image("MenuBarQuill").resizable().scaledToFit().frame(width: 20, height: 20).accessibilityHidden(true)
                        Text("FlyHigh").bold()
                        Spacer()
                        Text("Step \(shell.step) of 5").foregroundStyle(.secondary)
                    }.padding(.leading, 80).padding(.trailing, 20).frame(height: 48)
                }
                ScrollView {
                    if shell.step == 2 {
                        VStack(spacing: 24) {
                            illustration
                            ModelsView(models: shell.models, privacy: shell.privacy, setup: true)
                                .padding(.horizontal, 32)
                        }
                    } else {
                        stepContents.padding(.horizontal, 28).padding(.vertical, 16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.defaultScrollAnchor(shell.step == 2 ? .top : .center, for: .alignment)
                HStack {
                    Button("Back") { advance(-1) }.keyboardShortcut(.cancelAction)
                    Spacer()
                    next
                }.overlay {
                    if shell.step == 2 {
                        HStack(spacing: 8) {
                            ForEach(1...5, id: \.self) { n in
                                Circle().fill(n == 2 ? Color.blue : Color.secondary.opacity(0.25)).frame(width: 6, height: 6)
                            }
                        }.accessibilityElement().accessibilityLabel("Step 2 of 5")
                    }
                }.padding(.horizontal, 20).frame(height: 68)
            }
        }
    }

    // These are single-resolution illustrations, not named images in the app icon catalog.
    private static let day = NSImage(contentsOf: Bundle.main.url(forResource: "CurrentLight@2x", withExtension: "png")!)!
    private static let night = NSImage(contentsOf: Bundle.main.url(forResource: "CurrentDark@2x", withExtension: "png")!)!
    private static let feather = NSImage(contentsOf: Bundle.main.url(forResource: "CurrentFeather@2x", withExtension: "png")!)!

    private var illustration: some View {
        Image(nsImage: scheme == .dark ? Self.night : Self.day).resizable().scaledToFill()
            .overlay {
                let feather = Image(nsImage: Self.feather).resizable().scaledToFit()
                if shell.step == 0 && !reduceMotion {
                    FloatingFeather(feather: feather)
                } else { feather }
            }
            .frame(maxWidth: .infinity).frame(height: shell.step == 0 ? 250 : 260).clipped()
            .overlay {
                if shell.step == 2 {
                    Path { path in
                        path.move(to: CGPoint(x: 173, y: 220))
                        path.addCurve(to: CGPoint(x: 404, y: 152), control1: CGPoint(x: 237, y: 250),
                                      control2: CGPoint(x: 360, y: 225))
                    }
                    .stroke(.white, style: StrokeStyle(lineWidth: 1.35, lineCap: .round,
                                                      dash: shell.models.ready ? [] : [1, 5]))
                    .overlay(alignment: .topLeading) {
                        Image(systemName: shell.models.ready ? "checkmark" : "key")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(Color(red: 0.17, green: 0.22, blue: 0.54))
                            .frame(width: 48, height: 48)
                            .background(LinearGradient(colors: [.white, Color(red: 0.62, green: 0.71, blue: 0.96)],
                                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
                            .overlay(Circle().stroke(.white)).offset(x: 394, y: 106)
                    }
                    .shadow(color: .white.opacity(0.7), radius: 4)
                }
            }
            .overlay(alignment: .top) {
                Text("FlyHigh").font(.custom("AvenirNext-Bold", size: 17)).tracking(-0.9)
                    .foregroundStyle(.white).padding(.top, 12)
            }.accessibilityHidden(true)
    }

    private var next: some View {
        Button {
            if shell.step == 5 { shell.closeSetup?() } else { advance(1) }
        } label: {
            if shell.step == 4 {
                reserved(["Skip practice", "Finish"], index: completed.isEmpty ? 0 : 1)
            } else {
                Text(nextTitle).frame(minWidth: 76)
            }
        }.buttonStyle(.borderedProminent).controlSize(.large)
            .keyboardShortcut(.defaultAction).disabled(!eligible)
    }

    @ViewBuilder private var stepContents: some View {
        switch shell.step {
        case 1: permissions
        case 3:
            VStack(alignment: .leading, spacing: 18) {
                Heading(title: "Set your shortcut")
                ShortcutView(editor: shell.shortcut)
            }
        case 4: practiceTasks
        default:
            VStack(spacing: 15) {
                AppMark()
                    .overlay(alignment: .bottom) {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 32))
                            .foregroundStyle(.white, Color.current).accessibilityHidden(true)
                            .offset(x: 36).transition(.scale)
                            .modifier(ReadySeal())
                    }
                Heading(title: "FlyHigh is ready")
                Text("Press \(shell.shortcut.label) to open the command bar.")
                Text("Task control isn’t connected yet.").foregroundStyle(.secondary)
            }.multilineTextAlignment(.center)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading(title: "Allow access")
            Text("Allow FlyHigh in System Settings. You can type without a microphone.")
            VStack(spacing: 12) {
                permission("Screen Recording", "See the app you’re working in", report.screenRecording)
                Divider()
                permission("Accessibility", "Click and type on your behalf", report.accessibility)
                Divider()
                permission("Microphone", "Listen to commands · Optional", report.microphone)
            }.padding(16).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
            if !report.screenRecording.granted || access.requiresRestart {
                Text("After allowing Screen Recording, restart FlyHigh to apply the change.")
                Button("Restart FlyHigh", action: restart)
            }
            if let restartError { Text(restartError).foregroundStyle(.red) }
        }.task {
            while !Task.isCancelled {
                refreshAccess()
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccess()
        }
    }

    private func refreshAccess() {
        report = PermissionReport.current
        if shell.permissionHelper.refresh(report), shell.step == 1, access.ready { advance(1) }
    }

    private func permission(_ name: LocalizedStringKey, _ detail: LocalizedStringKey, _ entry: PermissionReport.Entry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).bold()
                Text(detail).foregroundStyle(.secondary)
                Text(entry.granted ? "Allowed" : "Not allowed").foregroundStyle(.secondary)
            }
            Spacer()
            if entry.settingsUrl == MicrophonePermission.settingsURL, MicrophonePermission.state == .undecided {
                Button("Allow") {
                    Task {
                        _ = await MicrophonePermission.request()
                        report = PermissionReport.current
                    }
                }.accessibilityLabel("Allow microphone")
            } else {
                permissionButton(name, granted: entry.granted, url: entry.settingsUrl)
            }
        }
    }

    private func permissionButton(_ name: LocalizedStringKey, granted: Bool, url: URL) -> some View {
        let action: LocalizedStringKey = granted ? "Revoke" : "Allow"
        let red = scheme == .dark ? Color(red: 1, green: 0.59, blue: 0.59) : Color(red: 0.706, green: 0.137, blue: 0.169)
        return Button { shell.permissionHelper.open(url, granted: granted) } label: {
            Text(action).foregroundStyle(granted ? red : .primary)
        }.buttonStyle(.bordered).accessibilityLabel("\(Text(action)) \(Text(name)) in System Settings")
    }

    private func restart() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--resume-permissions"]
        Task {
            do {
                _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
                NSApp.terminate(nil)
            } catch { restartError = error.localizedDescription }
        }
    }

    // All alternatives participate in layout, but only the visible one is read aloud.
    private func reserved(_ labels: [LocalizedStringKey], index: Int) -> some View {
        ZStack(alignment: .leading) {
            ForEach(labels.indices, id: \.self) { i in
                Text(labels[i]).fixedSize(horizontal: false, vertical: true)
                    .opacity(i == index ? 1 : 0).accessibilityHidden(i != index)
            }
        }
    }

    private var practiceTasks: some View {
        VStack(alignment: .leading, spacing: 14) {
            Heading(title: "Try a task")
            let ink = SetupInk(scheme)
            HStack(spacing: 0) {
                ForEach(0..<2) { index in
                    let selected = practice == index
                    Button {
                        practice = index
                    } label: {
                        Text(index == 0 ? "Reminders" : "Mail")
                            .fontWeight(.medium).foregroundStyle(ink.text.opacity(selected ? 1 : 0.8))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(selected ? ink.surface : .clear, in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3).frame(width: 280)
            .background(ink.soft, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ink.line))
            .accessibilityElement(children: .contain).accessibilityLabel("Sample app")
            let done = completed.contains(practice)
            VStack(alignment: .leading, spacing: 14) {
                reserved(["Today · Studio", "Drafts · To Mira"], index: practice).bold()
                reserved(["○ Order prints\n○ Call the studio", "✓ Order prints\n○ Call the studio",
                          "Empty draft", "Thanks for reviewing the layouts, Mira!"], index: practice * 2 + (done ? 1 : 0))
                    .foregroundStyle(ink.text).padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(ink.paper.mix(with: ink.soft, by: 0.2), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ink.line))
                Button { completed.insert(practice) } label: {
                    reserved(["Mark “Order prints” complete", "Draft a thank-you"], index: practice)
                }.buttonStyle(FormActionStyle(setup: true, practice: true)).disabled(done)
                    .overlay(alignment: .trailing) {
                        if done && !reduceMotion {
                            Image("MenuBarQuill").resizable().frame(width: 24, height: 24)
                                .foregroundStyle(Color.current).modifier(PracticePointer())
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                reserved(["Only the sample app changes.", "Done in the sample app."], index: done ? 1 : 0).font(.callout)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .background(ink.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(ink.line))
        }
    }
}

struct SetupInk {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }
    var text: Color { dark ? Color(white: 0.99) : Color(red: 0.08, green: 0.10, blue: 0.25) }
    var paper: Color { dark ? Color(red: 0.14, green: 0.16, blue: 0.33) : Color(red: 0.96, green: 0.97, blue: 1) }
    var surface: Color { dark ? Color(red: 0.35, green: 0.39, blue: 0.61).opacity(0.6) : .white.opacity(0.72) }
    var soft: Color { dark ? Color(red: 0.62, green: 0.69, blue: 1).opacity(0.15) : Color.indigo.opacity(0.13) }
    var line: Color { text.opacity(0.2) }
    var link: Color { dark ? Color(red: 0.75, green: 0.84, blue: 1) : Color(red: 0.20, green: 0.17, blue: 0.65) }
}

struct FormActionStyle: ButtonStyle {
    let setup: Bool
    var practice = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let ink = SetupInk(scheme)
        let paper = setup ? ink.paper : Color(nsColor: .windowBackgroundColor)
        let link = setup ? ink.link : Color(nsColor: .linkColor)
        let shape = RoundedRectangle(cornerRadius: practice ? 12 : 6)
        configuration.label.fontWeight(.medium)
            .foregroundStyle(practice ? ink.link : setup ? ink.text : Color.primary)
            .padding(.horizontal, practice ? 20 : 12).frame(minHeight: practice ? 36 : 28)
            .background(paper.mix(with: link, by: configuration.isPressed ? 0.26 : practice ? 0.12 : 0.14), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.65 : 0.16)))
            .opacity(enabled || contrast == .increased ? 1 : 0.72)
    }
}

struct SetupGlass: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let dark = scheme == .dark
        let colors = dark
            ? [Color(red: 0.086, green: 0.17, blue: 0.365), Color(red: 0.14, green: 0.137, blue: 0.33), Color(red: 0.225, green: 0.2, blue: 0.4)]
            : [Color(red: 0.965, green: 0.99, blue: 1), Color(red: 0.914, green: 0.925, blue: 1), Color(red: 0.93, green: 0.9, blue: 1)]
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            .opacity(contrast == .increased ? 1 : 0.86).background(.ultraThinMaterial)
    }
}

private struct FloatingFeather<Feather: View>: View {
    let feather: Feather
    @State private var arrived = false
    @State private var drifting = false
    var body: some View {
        feather.rotationEffect(.degrees(drifting ? 6 : -4))
            .offset(x: drifting ? 12 : -6, y: drifting ? -13 : 5)
            .shadow(color: .indigo.opacity(0.35), radius: 10, y: 8)
            .rotationEffect(.degrees(arrived ? 0 : -26)).scaleEffect(arrived ? 1 : 0.68)
            .offset(x: arrived ? 24 : -144, y: arrived ? 0 : 72).opacity(arrived ? 1 : 0)
            .onAppear {
                withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 1.2)) { arrived = true }
                withAnimation(.easeInOut(duration: 2.2).repeatForever()) { drifting = true }
            }
    }
}

private struct ReadySeal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var appeared = false
    func body(content: Content) -> some View {
        content.scaleEffect(appeared || reduced ? 1 : 0)
            .onAppear { withAnimation(reduced ? nil : .spring(duration: 0.56).delay(0.36)) { appeared = true } }
    }
}

private struct PracticePointer: ViewModifier {
    @State private var arrived = false
    func body(content: Content) -> some View {
        content.offset(x: arrived ? 8 : 100, y: arrived ? 4 : -56)
            .opacity(arrived ? 0 : 1)
            .onAppear { withAnimation(.easeInOut(duration: 0.92)) { arrived = true } }
    }
}
