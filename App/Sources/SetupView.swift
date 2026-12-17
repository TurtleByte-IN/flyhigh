import SwiftUI

struct SetupView: View {
    @Bindable var shell: Shell
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var report = PermissionReport.current
    @State private var microphone: Bool?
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
        case 3: !shell.shortcut.recording && shell.shortcut.conflicts.isEmpty && shell.shortcut.controller != nil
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

    var body: some View {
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
                    Button("Back") { shell.step -= 1 }.keyboardShortcut(.cancelAction)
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
        .id(shell.step)
        .transition(.opacity)
        .animation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.24), value: shell.step)
    }

    // These are single-resolution illustrations, not named images in the app icon catalog.
    private static let day = NSImage(contentsOf: Bundle.main.url(forResource: "CurrentLight@2x", withExtension: "png")!)!
    private static let night = NSImage(contentsOf: Bundle.main.url(forResource: "CurrentDark@2x", withExtension: "png")!)!

    private var illustration: some View {
        Image(nsImage: scheme == .dark ? Self.night : Self.day).resizable().scaledToFill()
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
            if shell.step == 5 { shell.closeSetup?() } else { shell.step += 1 }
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
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Microphone").bold()
                        Text("Listen to commands · Optional").foregroundStyle(.secondary)
                        if microphone == nil { Text("Not connected").foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if microphone == false {
                        Button("Allow") { shell.voice?.requestMicrophone() }.accessibilityLabel("Allow microphone")
                    } else {
                        permissionButton("Microphone", granted: microphone,
                                         url: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                    }
                }
            }.padding(16).background(.background, in: RoundedRectangle(cornerRadius: 14))
            if !report.screenRecording.granted || access.requiresRestart {
                Text("After allowing Screen Recording, restart FlyHigh to apply the change.")
                Button("Restart FlyHigh", action: restart)
            }
            if let restartError { Text(restartError).foregroundStyle(.red) }
        }.task {
            while !Task.isCancelled {
                report = PermissionReport.current
                microphone = shell.voice?.microphoneGranted
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func permission(_ name: LocalizedStringKey, _ detail: LocalizedStringKey, _ entry: PermissionReport.Entry) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).bold()
                Text(detail).foregroundStyle(.secondary)
                Text(entry.granted ? "Allowed" : "Not allowed").foregroundStyle(.secondary)
            }
            Spacer()
            permissionButton(name, granted: entry.granted, url: entry.settingsUrl)
        }
    }

    private func permissionButton(_ name: LocalizedStringKey, granted: Bool?, url: URL) -> some View {
        let action: LocalizedStringKey = granted == nil ? "Settings…" : (granted == true ? "Revoke" : "Allow")
        let red = scheme == .dark ? Color(red: 1, green: 0.59, blue: 0.59) : Color(red: 0.706, green: 0.137, blue: 0.169)
        return Button { NSWorkspace.shared.open(url) } label: {
            Text(action).foregroundStyle(granted == true ? red : .primary)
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
            Picker("Sample app", selection: $practice) {
                Text("Reminders").tag(0)
                Text("Mail").tag(1)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 280)
            let done = completed.contains(practice)
            VStack(alignment: .leading, spacing: 14) {
                reserved(["Today · Studio", "Drafts · To Mira"], index: practice).bold()
                reserved(["○ Order prints\n○ Call the studio", "✓ Order prints\n○ Call the studio",
                          "Empty draft", "Thanks for reviewing the layouts, Mira!"], index: practice * 2 + (done ? 1 : 0))
                Button { completed.insert(practice) } label: {
                    reserved(["Mark “Order prints” complete", "Draft a thank-you"], index: practice)
                }.buttonStyle(.borderedProminent).disabled(done)
                reserved(["Only the sample app changes.", "Done in the sample app."], index: done ? 1 : 0).font(.callout)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(.background, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}
