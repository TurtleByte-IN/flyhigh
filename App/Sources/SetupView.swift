import SwiftUI

struct SetupView: View {
    @Bindable var shell: Shell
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
        case 4: completed.isEmpty ? "Skip practice" : "Finish"
        case 5: "Open FlyHigh →"
        default: "Continue"
        }
    }

    var body: some View {
        HStack {
            Image("MenuBarQuill").resizable().scaledToFit().frame(width: 20, height: 20).accessibilityHidden(true)
            Text("FlyHigh").bold()
            Spacer()
            if shell.step == 0 { Text("macOS 26 · Apple silicon") } else { Text("Step \(shell.step) of 5") }
        }
        Group {
            switch shell.step {
            case 1: permissions
            case 2:
                Heading(title: "Choose a model")
                ModelsView(models: shell.models, privacy: shell.privacy)
            case 3:
                Heading(title: "Set your shortcut")
                ShortcutView(editor: shell.shortcut)
            case 4: practiceTasks
            default:
                VStack(spacing: 15) {
                    AppMark()
                    Heading(title: shell.step == 0 ? "Welcome to FlyHigh" : "FlyHigh is ready")
                    if shell.step == 0 {
                        Text("Speak or type to work in your Mac apps. Try a task safely in a sample app.")
                    } else {
                        Text("Press \(shell.shortcut.label) to open the command bar.")
                        Text("Task control isn’t connected yet.").foregroundStyle(.secondary)
                    }
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 16)
            }
        }
        HStack {
            if shell.step == 0 { Text("Free · MIT license").foregroundStyle(.secondary) }
            else { Button("Back") { shell.step -= 1 } }
            Spacer()
            Button(nextTitle) {
                if shell.step == 5 { shell.closeSetup?() } else { shell.step += 1 }
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!eligible)
        }.padding(.top, 6)
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 16) {
            Heading(title: "Allow access")
            Text("Allow FlyHigh in System Settings. You can type without a microphone.")
            VStack(spacing: 12) {
                permission("Screen Recording", report.screenRecording)
                Divider()
                permission("Accessibility", report.accessibility)
                Divider()
                HStack {
                    Text("Microphone · Optional")
                    Spacer()
                    if let microphone {
                        if microphone { Label("Allowed", systemImage: "checkmark") }
                        else { Button("Allow microphone") { shell.voice?.requestMicrophone() } }
                    } else { Text("Not connected").foregroundStyle(.secondary) }
                    Link("Settings…", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
                        .accessibilityLabel("Open Microphone settings")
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

    private func permission(_ name: LocalizedStringKey, _ entry: PermissionReport.Entry) -> some View {
        HStack {
            Text(name)
            Spacer()
            if entry.granted { Label("Allowed", systemImage: "checkmark") }
            Link(entry.granted ? "Settings…" : "Open Settings…", destination: entry.settingsUrl)
                .accessibilityLabel("Open settings for \(Text(name))")
        }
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

    private var practiceTasks: some View {
        VStack(alignment: .leading, spacing: 14) {
            Heading(title: "Try a task")
            Picker("Sample app", selection: $practice) {
                Text("Reminders").tag(0)
                Text("Mail").tag(1)
            }.pickerStyle(.segmented)
            let done = completed.contains(practice)
            VStack(alignment: .leading, spacing: 14) {
                if practice == 0 {
                    Text("Today · Studio").bold()
                    Label("Order prints", systemImage: done ? "checkmark.circle.fill" : "circle")
                        .accessibilityValue(done ? "Complete" : "Incomplete")
                    Label("Call the studio", systemImage: "circle")
                } else {
                    Text("Drafts · To Mira").bold()
                    Text(done ? "Thanks for reviewing the layouts, Mira!" : "Empty draft")
                }
                Button(practice == 0 ? "Mark “Order prints” complete" : "Draft a thank-you") { completed.insert(practice) }
                    .buttonStyle(.borderedProminent).disabled(done)
                Text(done ? "Done in the sample app." : "Only the sample app changes.").font(.callout)
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).background(.background, in: RoundedRectangle(cornerRadius: 14))
        }
    }
}
