/// The one module that talks to model providers. No provider SDK, type or network call lives
/// outside it; the rest of FlyHigh sees only what is declared here.
///
/// Interface only: no provider is implemented yet.

/// How an engine converses with its model.
public enum EngineKind: String, Sendable, Codable, CaseIterable {
    /// One request per turn; commands are executed line by line as the reply streams.
    case turnBased
    /// One open session that hears and sees continuously.
    case alwaysListening
}

/// Which model runs. A setting, never a code change.
public struct ModelChoice: Sendable, Hashable, Codable {
    /// The provider's name, such as `openai`, `anthropic`, `google` or `local`.
    public var provider: String
    /// The provider's own identifier for the model.
    public var model: String
    public var engine: EngineKind

    public init(provider: String, model: String, engine: EngineKind) {
        self.provider = provider
        self.model = model
        self.engine = engine
    }
}

/// What the user asked for in one turn.
public struct TurnInput: Sendable, Equatable {
    public var instruction: String

    public init(instruction: String) {
        self.instruction = instruction
    }
}

/// What a model sends back while it replies.
public enum ModelEvent: Sendable, Equatable {
    /// One complete command line, ready to execute.
    case commandLine(String)
}

/// A model that turns a request into a stream of commands. The stream ends when the reply ends.
public protocol ModelEngine: Sendable {
    func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error>
}
