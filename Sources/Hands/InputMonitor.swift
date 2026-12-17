import ApplicationServices
import Carbon.HIToolbox
import Clocks
import Commands
import Synchronization

/// Something the user did with the pointer or keyboard themselves.
public struct UserInput: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case pointerMoved
        /// A button went down, a drag moved, or the wheel turned.
        case click
        case scroll
        case key
        /// The Escape key, which is also a key.
        case escape
    }

    public let kind: Kind
    /// Where the pointer was, in global display coordinates.
    public let location: CGPoint
    public let at: Instant
}

/// When the user last used the pointer and the keyboard, for the quiet periods.
public final class UserActivity: Sendable {
    private struct Last {
        var pointer: Instant?
        var keyboard: Instant?
        var click: Instant?
    }

    private let last = Mutex(Last())

    public init() {}

    /// When the user last did anything at all, as far as this has been told.
    public var lastInput: Instant? {
        last.withLock { [$0.pointer, $0.keyboard, $0.click].compactMap { $0 }.max() }
    }

    public func note(_ input: UserInput) {
        last.withLock { last in
            switch input.kind {
            case .pointerMoved: last.pointer = input.at
            case .click, .scroll: last.click = input.at
            case .key, .escape: last.keyboard = input.at
            }
        }
    }

    /// How long a command of this kind must still wait for the user's hands to be still, in
    /// milliseconds. Zero when it may run now.
    ///
    /// After the user clicks, drags or scrolls, every command waits. After a key, keyboard
    /// commands, clicks and drag starts wait. After the pointer moves, clicks and drag starts
    /// wait.
    public func quietRemaining(before command: Command, settings: HandsSettings, now: Instant = .now) -> Double {
        let (usesPointerButton, usesKeyboard): (Bool, Bool) = switch command {
        case .click, .holdMouse: (true, false)
        case .press, .text, .hotkey, .holdKey: (false, true)
        default: (false, false)
        }
        // These move nothing on screen, so there is nothing of the user's to disturb.
        switch command {
        case .sleep, .wait, .confirm, .confirmCancel, .say, .done, .release: return 0
        default: break
        }
        return last.withLock { last in
            func remaining(_ since: Instant?, _ quiet: Double) -> Double {
                guard let since else { return 0 }
                return max(0, quiet - now.milliseconds(since: since))
            }
            var wait = remaining(last.click, settings.clickQuietMilliseconds)
            if usesPointerButton || usesKeyboard {
                wait = max(wait, remaining(last.keyboard, settings.keyboardQuietMilliseconds))
            }
            if usesPointerButton {
                wait = max(wait, remaining(last.pointer, settings.pointerQuietMilliseconds))
            }
            return wait
        }
    }
}

/// Watches the user's own pointer and keyboard input, system-wide, without touching it. Events
/// FlyHigh posted itself carry `flyHighEventTag` and are left out.
///
/// Needs the Accessibility permission, like posting input does.
public final class InputMonitor: @unchecked Sendable {
    // @unchecked: `tap` and `source` are touched only in `start` and `stop`, which the caller
    // must not run at the same time.

    public let activity = UserActivity()
    /// Each input as it happens. A reader that falls behind loses the oldest.
    public let inputs: AsyncStream<UserInput>

    private let continuation: AsyncStream<UserInput>.Continuation
    private let thread = RunLoopThread(name: "in.turtlebyte.flyhigh.hands.monitor")
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    public init() {
        (inputs, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
    }

    deinit {
        stop()
        continuation.finish()
        thread.stop()
    }

    public func start() throws(HandsError) {
        guard tap == nil else { return }
        let types: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged,
            .rightMouseDragged, .otherMouseDragged, .scrollWheel, .keyDown, .flagsChanged,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                Unmanaged<InputMonitor>.fromOpaque(context).takeUnretainedValue().received(type, event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask,
            callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { throw .monitoringNotPermitted }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)!
        thread.add(source)
        self.tap = tap
        self.source = source
    }

    public func stop() {
        guard let tap, let source else { return }
        self.tap = nil
        self.source = nil
        // On the monitor's thread, so no event is still being handled when this returns.
        nonisolated(unsafe) let port = tap
        nonisolated(unsafe) let runLoopSource = source
        let thread = thread
        thread.sync {
            CGEvent.tapEnable(tap: port, enable: false)
            thread.remove(runLoopSource)
            CFMachPortInvalidate(port)
        }
    }

    private func received(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != flyHighEventTag else { return }
        let kind: UserInput.Kind
        switch type {
        case .mouseMoved: kind = .pointerMoved
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .rightMouseDragged,
             .otherMouseDragged: kind = .click
        case .scrollWheel: kind = .scroll
        case .keyDown:
            kind = event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape) ? .escape : .key
        case .flagsChanged: kind = .key
        default: return
        }
        let input = UserInput(kind: kind, location: event.location, at: .now)
        activity.note(input)
        continuation.yield(input)
    }
}
