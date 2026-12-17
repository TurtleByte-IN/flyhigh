import Model

/// A bench stand-in for a model: it replies with a fixed script after delays you choose. It
/// calls no model and knows nothing; it exists so the bench can time everything around the
/// model with the model's own time as a parameter. It is part of the bench and is never linked
/// into the app.
struct BenchStandInEngine: ModelEngine {
    let script: [String]
    let firstTokenDelay: Duration
    let commandGap: Duration

    func respond(to turn: TurnInput) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Task.sleep(for: firstTokenDelay)
                    for (index, line) in script.enumerated() {
                        if index > 0 { try await Task.sleep(for: commandGap) }
                        continuation.yield(.commandLine(line))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
