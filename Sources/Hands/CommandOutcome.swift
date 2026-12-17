import Clocks
import Commands

/// Why a command did not run. `kind` is the name; `message` is what the model is told.
public struct CommandFailure: Error, Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// The line could not be read as a command.
        case rejected
        /// Something outside Hands said no; Safety, for one.
        case refused
        /// The command needs a picture and the reply came with none.
        case noPicture
        case outsidePicture
        /// What is at the target changed after the picture was taken.
        case stale
        case noLiveMap
        case elementGone
        case elementChanged
        case elementDisabled
        /// The app did not answer within the messaging timeout, asked three times.
        case appNotResponding
        /// The command needs nothing held, and something is.
        case keysHeld
        case alreadyHeld
        case keyUnavailable
        case unknownHotkey
        case hotkeyDisabled
        case appNotFound
        case appAmbiguous
        case appDidNotOpen
        case confirmCancelled
        case waitTooLong
        /// Stopped, or the user's own input did not leave room.
        case interrupted
        /// The app the keys were for is not in front and did not come forward. Nothing was posted.
        case appNotInFront
        /// The password field that was clicked no longer has the keyboard. Nothing was posted.
        case keyboardElsewhere
        case eventFailed
    }

    public let kind: Kind
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

/// What became of one line.
public struct CommandOutcome: Sendable, Equatable {
    public enum Route: String, Sendable {
        /// An accessibility action in the app; the pointer did not move.
        case accessibility
        /// Real input events.
        case events
        /// Asked of macOS: launching an app.
        case system
        /// Nothing for Hands to do: `sleep`, `say`, `done` and the like.
        case none
    }

    /// The line as the model wrote it.
    public let line: String
    /// `nil` when the line could not be read.
    public let command: Command?
    /// When Hands was handed the line.
    public let received: Instant
    /// When the first input was posted or the accessibility action was sent. `nil` when nothing was.
    public let started: Instant?
    public let finished: Instant
    public let route: Route
    /// The app took the accessibility action and did not answer in time. Apple: "This does not
    /// necessarily mean that the function has failed" (AXUIElement.h, `AXUIElementPerformAction`).
    public let isUnconfirmed: Bool
    public let failure: CommandFailure?
    /// The Mac's own pointer was used: the app could only be driven with it. Unless FlyHigh
    /// has taken the pointer over, it was put back where the user had it.
    public internal(set) var usedRealPointer = false

    public var succeeded: Bool { failure == nil }
}

/// What ran and what did not in one reply of the model.
public struct ReplyReport: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case ran(CommandOutcome.Route, unconfirmed: Bool)
        case failed(CommandFailure)
        /// Came after a failed line, so it was not run.
        case skipped
    }

    public struct Line: Sendable, Equatable {
        public let text: String
        public let status: Status
    }

    public internal(set) var lines: [Line] = []
    /// What was let go when a line failed, by the grammar's names.
    public internal(set) var released: [String] = []

    public var failed: Bool {
        lines.contains { if case .failed = $0.status { true } else { false } }
    }

    /// The report as text for the model, to send with the next picture.
    public var feedback: String {
        guard !lines.isEmpty else { return "No commands were run." }
        var text = "Command results:\n"
        for line in lines {
            switch line.status {
            case .ran(_, unconfirmed: false): text += "ok: \(line.text)\n"
            case .ran(_, unconfirmed: true): text += "sent, not confirmed by the app: \(line.text)\n"
            case .failed(let failure): text += "failed: \(line.text) (\(failure.kind.rawValue): \(failure.message))\n"
            case .skipped: text += "skipped: \(line.text)\n"
            }
        }
        if failed {
            text += "The rest of the reply was skipped."
            text += released.isEmpty
                ? " Nothing was held."
                : " Released: \(released.joined(separator: ", "))."
            text += " Earlier commands may already have taken effect. Use the new picture to decide what to do"
                + " next. Do not repeat those actions blindly."
        }
        return text
    }
}
