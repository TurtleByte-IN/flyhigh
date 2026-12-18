import Loop
import SwiftUI

/// Starts and stops the practice tasks of setup: the task controller, which runs them through
/// the task loop as it runs a real task.
@MainActor protocol PracticeDriver: AnyObject {
    func practice(_ sample: PracticeSample)
    func stopPractice()
}

/// The two sample apps of setup's practice step, sample Reminders and sample Mail, and what a
/// practice task may see and do there. Setup draws them; `PracticeHands` acts on them through
/// `click` and `type`; `PracticeEyes` sees them through `picture`. Nothing else of FlyHigh's
/// windows is reachable through it.
@MainActor @Observable final class PracticeSample: PracticeSurface {
    enum Area: Hashable { case sample, content, box }

    /// Which sample shows: 0 is Reminders, 1 is Mail.
    var shown = 0 { didSet { changed() } }
    /// “Order prints” and “Call the studio” are ticked.
    private(set) var ticked = [false, false]
    private(set) var draft = ""
    private(set) var draftHasKeyboard = true
    /// A practice task runs, for the sample `runs`.
    private(set) var runs: Int?
    /// The samples whose task was carried out.
    private(set) var completed: Set<Int> = []
    private(set) var version: UInt64 = 0

    /// The setup window, for where the sample is on screen and how it is drawn.
    @ObservationIgnored weak var window: NSWindow?
    /// Where each area is in the window, in SwiftUI's window coordinates.
    @ObservationIgnored private var areas: [Area: CGRect] = [:]

    var running: Bool { runs != nil }

    /// What the model is asked, for the sample that shows.
    var request: String {
        shown == 0
            ? String(localized: "In the sample Reminders list, mark “Order prints” complete.")
            : String(localized: "In the sample Mail draft to Mira, write: Thanks for reviewing the layouts, Mira!")
    }

    /// Whether the sample's task is carried out: what the practice button asks for is there.
    func isDone(_ sample: Int) -> Bool {
        sample == 0 ? ticked[0] : !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func began() {
        runs = shown
    }

    /// The task ended. It counts only when the sample shows what was asked.
    func ended(_ state: TaskState) {
        guard let sample = runs else { return }
        runs = nil
        if case .finished = state, isDone(sample) { completed.insert(sample) }
    }

    func measured(_ area: Area, _ rect: CGRect?) {
        guard areas[area] != rect else { return }
        areas[area] = rect
        changed()
    }

    private func changed() {
        version += 1
    }

    // MARK: - PracticeSurface

    var screenRect: CGRect? {
        areas[.sample].flatMap(global)
    }

    var elements: [PracticeElement] {
        if shown == 0 {
            // One line of the list per task, each half of the list's text.
            guard let content = areas[.content].flatMap(global) else { return [] }
            let half = content.height / 2
            return [
                PracticeElement(id: 1, role: "checkbox", name: String(localized: "Order prints"),
                                frame: CGRect(x: content.minX, y: content.minY, width: content.width, height: half)),
                PracticeElement(id: 2, role: "checkbox", name: String(localized: "Call the studio"),
                                frame: CGRect(x: content.minX, y: content.minY + half, width: content.width, height: half))
            ]
        }
        guard let box = areas[.box].flatMap(global) else { return [] }
        return [PracticeElement(id: 3, role: "textarea", name: String(localized: "Message to Mira"), frame: box,
                                isFocused: draftHasKeyboard)]
    }

    func click(_ id: UInt32) {
        switch id {
        case 1, 2: ticked[Int(id) - 1].toggle()
        case 3: draftHasKeyboard = true
        default: return
        }
        changed()
    }

    func type(_ text: String) -> Bool {
        guard shown == 1, draftHasKeyboard else { return false }
        draft += text
        changed()
        return true
    }

    /// The sample as the model sees it: drawn again from the same view, on an opaque ground
    /// close to the card's, at the display's scale. Only the sample is drawn.
    func picture() -> CGImage? {
        guard let window, let area = areas[.sample] else { return nil }
        let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let view = PracticeSampleView(sample: self, measures: false)
            .frame(width: area.width, height: area.height, alignment: .topLeading)
            .background(dark ? Color(red: 67 / 255, green: 73 / 255, blue: 127 / 255) : .white)
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = window.backingScaleFactor
        return renderer.cgImage
    }

    /// A rectangle of the window in global display coordinates: points, origin at the top left
    /// of the main display, y downwards.
    private func global(_ local: CGRect) -> CGRect? {
        guard let window, window.isVisible, let main = NSScreen.screens.first else { return nil }
        let frame = window.frame
        return CGRect(x: frame.minX + local.minX, y: main.frame.maxY - frame.maxY + local.minY,
                      width: local.width, height: local.height)
    }
}

/// The sample itself: its title and its content, as setup shows it and as the model sees it.
struct PracticeSampleView: View {
    let sample: PracticeSample
    /// Whether to report where it is: only the copy on screen does.
    var measures = true
    @Environment(\.colorScheme) private var scheme

    /// Every state the design shows, so the box keeps one size whatever shows.
    private static let designed: [LocalizedStringKey] = [
        "○ Order prints\n○ Call the studio", "✓ Order prints\n○ Call the studio",
        "Empty draft", "Thanks for reviewing the layouts, Mira!"
    ]

    var body: some View {
        let ink = SetupInk(scheme)
        VStack(alignment: .leading, spacing: 14) {
            ReservedText(labels: ["Today · Studio", "Drafts · To Mira"], index: sample.shown).bold()
            ZStack(alignment: .leading) {
                ForEach(Self.designed.indices, id: \.self) { i in
                    Text(Self.designed[i]).fixedSize(horizontal: false, vertical: true)
                        .opacity(0).accessibilityHidden(true)
                }
                content.fixedSize(horizontal: false, vertical: true)
                    .measure(.content, in: sample, if: measures)
            }
            .foregroundStyle(ink.text).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ink.soft, in: RoundedRectangle(cornerRadius: 8))
            .measure(.box, in: sample, if: measures)
        }
        .measure(.sample, in: sample, if: measures)
        .onDisappear { if measures { [.sample, .content, .box].forEach { sample.measured($0, nil) } } }
    }

    /// What the sample holds now, in the design's own words while it matches one of them.
    private var content: Text {
        if sample.shown == 0 {
            switch (sample.ticked[0], sample.ticked[1]) {
            case (false, false): return Text(Self.designed[0])
            case (true, false): return Text(Self.designed[1])
            case (let first, let second):
                return Text(verbatim: "\(first ? "✓" : "○") \(String(localized: "Order prints"))\n"
                    + "\(second ? "✓" : "○") \(String(localized: "Call the studio"))")
            }
        }
        return sample.draft.isEmpty ? Text(Self.designed[2]) : Text(verbatim: sample.draft)
    }
}

/// Several labels in one place: all take part in the layout, so it keeps one size, and only
/// the one at `index` shows and is read aloud.
struct ReservedText: View {
    let labels: [LocalizedStringKey]
    let index: Int

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(labels.indices, id: \.self) { i in
                Text(labels[i]).fixedSize(horizontal: false, vertical: true)
                    .opacity(i == index ? 1 : 0).accessibilityHidden(i != index)
            }
        }
    }
}

private extension View {
    func measure(_ area: PracticeSample.Area, in sample: PracticeSample, if measures: Bool) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            if measures { sample.measured(area, rect) }
        }
    }
}
