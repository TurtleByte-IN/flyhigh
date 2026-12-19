import Clocks
import Foundation
import Model

/// Where a task stands, for whoever shows it. Every text is a plain sentence for the user; none
/// quotes text read from the screen, except `waitingForPrompt.words`, which is the prompt's own
/// text shown beside the reason so the user knows which prompt to answer.
public enum TaskState: Sendable, Equatable {
    /// Listening for a spoken task; `heard` is what was understood so far. No task runs yet.
    case listening(heard: String)
    /// Working. `status` says what on, and is empty when there is nothing to add.
    case working(status: String)
    /// A safety pause: the action runs at `until` unless the user cancels, or sooner when they
    /// say now. The loop owns the deadline; a display that reaches zero authorises nothing.
    case pausing(reason: String, until: Instant)
    /// FlyHigh is about to send a message it wrote where the user asked, and waits for the
    /// user's yes: `confirmNow()`, or yes said aloud. There is no deadline: it never sends by
    /// itself. Cancel ends the task and no said aloud (`declineSend()`) refuses the send; either
    /// way the draft stays where it was written, unsent.
    case askingToSend
    /// macOS asks for a permission. FlyHigh does not answer it and does nothing until the user
    /// has. There is no deadline.
    case waitingForPrompt(reason: String, words: String?)
    /// The user took over, or pressed Pause. Nothing happens until `resume()`.
    case takenOver
    case finished(summary: String)
    case failed(TaskFailure)
    /// The user stopped the task.
    case stopped

    /// Whether the task is over.
    public var isFinal: Bool {
        switch self {
        case .finished, .failed, .stopped: true
        default: false
        }
    }
}

/// Why a task ended without being finished.
public struct TaskFailure: Error, Sendable, Equatable {
    public enum Kind: String, Sendable {
        /// The chosen model needs a key and none is saved.
        case missingKey
        /// A subscription route needs the user: sign in again, or the plan is used up.
        case plan
        case network
        /// The provider said no: a refused key, a limit, a model it does not have.
        case provider
        /// The model answered, but not in commands.
        case notCommands
        /// A safety rule refused, again and again.
        case refused
        /// The app FlyHigh was working in quit.
        case appQuit
        case permissionLost
        /// FlyHigh's own windows could not be kept out of the picture.
        case ownWindowsVisible
        case screen
        /// The task ran longer than a task may.
        case tooLong
        case setting
        /// The microphone is not allowed, missing, or stopped.
        case microphone
        /// Speech cannot be turned into text: no speech model for the language on this Mac.
        case speechModel

        /// Whether the person must do something before a task can run again: add a key, sign
        /// in, grant a permission, change a setting. Such a failure stays on screen until they
        /// act on it or dismiss it; any other is shown long enough to read and then goes (FLY-60).
        public var needsPerson: Bool {
            switch self {
            case .missingKey, .plan, .provider, .permissionLost, .screen, .setting, .microphone, .speechModel: true
            case .network, .notCommands, .refused, .appQuit, .ownWindowsVisible, .tooLong: false
            }
        }
    }

    public var kind: Kind
    /// What to tell the user.
    public var message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

extension TaskFailure {
    /// A model error, or trouble hearing, in plain words. Provider messages are already scrubbed
    /// of keys by `Model`.
    init(_ error: any Error) {
        if let hearing = error as? EarsError {
            self.init(hearing: hearing)
            return
        }
        guard let error = error as? ModelError else {
            let network = error is URLError || (error as NSError).domain == NSURLErrorDomain
            self = network
                ? TaskFailure(.network, "FlyHigh could not reach the model. Check your internet connection and try again.")
                : TaskFailure(.provider, "The model stopped answering: \(error.localizedDescription)")
            return
        }
        switch error {
        case .missingKey:
            self.init(.missingKey, "No key is saved for the chosen model. Add one in Settings, under Models.")
        case .planSignInNeeded:
            self.init(.plan, "Your ChatGPT sign-in has ended. Sign in again in Settings, under Models.")
        case .planUsageLimitReached:
            self.init(.plan, "Your ChatGPT plan has no usage left for now. Try again later, or switch to a key in Settings.")
        case .planUnavailable(let reason):
            self.init(.plan, "This ChatGPT account cannot be used in FlyHigh: \(reason)")
        case .claudeCodeNotReady(let status):
            switch status {
            case .notInstalled: self.init(.plan, "Claude Code is not installed on this Mac. Install it, or choose another model in Settings.")
            case .outdated: self.init(.plan, "Claude Code on this Mac is too old. Update it, or choose another model in Settings.")
            case .signedOut: self.init(.plan, "Claude Code is signed out. Sign in with \"\(ClaudeCode.signInCommand)\" in Terminal.")
            case .ready: self.init(.plan, "Claude Code could not be started.")
            }
        case .rejected(let status, let message):
            switch status {
            case 401, 403: self.init(.provider, "The provider refused the saved key. Check it in Settings, under Models.")
            case 429: self.init(.provider, "The provider says the limit is reached: \(message)")
            default: self.init(.provider, "The provider refused the request (\(status)): \(message)")
            }
        case .failed(let message):
            self.init(.provider, "The provider reported an error: \(message)")
        case .interrupted:
            self.init(.network, "The connection to the model broke off. Check your internet connection and try again.")
        case .unreachable:
            self.init(.network, "FlyHigh could not reach the model. Check your internet connection and try again.")
        case .unknownProvider(let name):
            self.init(.setting, "FlyHigh does not know the provider \"\(name)\". Choose a model in Settings.")
        case .unsupportedEngine:
            self.init(.setting, "The chosen model cannot run this way. Choose a model in Settings.")
        case .badSetting(let what):
            self.init(.setting, "A model setting cannot be used: \(what)")
        }
    }
}

extension TaskFailure {
    init(hearing error: EarsError) {
        switch error {
        case .microphoneNotAllowed:
            self.init(.microphone, "Allow the microphone for FlyHigh in System Settings, under Privacy & Security.")
        case .microphoneMissing:
            self.init(.microphone, "FlyHigh found no microphone. Connect one, or type the task instead.")
        case .microphoneFailed(let message):
            self.init(.microphone, "The microphone stopped working: \(message)")
        case .speechModelMissing(let language):
            self.init(.speechModel, "The speech model for \(language) is not on this Mac yet.")
        case .languageUnsupported(let language):
            self.init(.speechModel, "FlyHigh cannot understand speech in \(language). Type the task instead.")
        case .speechFailed(let message):
            self.init(.speechModel, "FlyHigh could not understand the speech: \(message)")
        }
    }
}
