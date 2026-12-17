/// The names of the stretches of time FlyHigh measures. The raw value is the name written to
/// bench output and logs.
///
/// `capture_to_ready_ms`, `ready_to_start_ms` and `execution_ms` are the names OpenAI Skydive
/// uses in its telemetry, kept so the numbers can be put side by side. What Skydive starts and
/// stops each clock on is not known; the definitions below are FlyHigh's.
public enum Span: String, Sendable, CaseIterable, Codable {
    /// A screen change was asked for (the pointer was moved) → the next frame arrived.
    case moveToFrame = "move_to_frame_ms"
    /// The frame arrived → the display shows it. Positive: the frame reaches us before the screen.
    case frameLead = "frame_lead_ms"
    /// The frame arrived from ScreenCaptureKit → it is ready to send to a model.
    case captureToReady = "capture_to_ready_ms"
    /// The model was asked → its first command arrived.
    case firstToken = "first_token_ms"
    /// The frame was ready → the first input was posted. Includes the model's time to first command.
    case readyToStart = "ready_to_start_ms"
    /// The first input was posted → the target app acknowledged the last one.
    case execution = "execution_ms"
    /// A click was posted → the target app handled it.
    case clickToAck = "click_to_ack_ms"
    /// The first key of a text was posted → the target app held the whole text.
    case textToAck = "text_to_ack_ms"
    /// The frame arrived → the target app acknowledged the last input.
    case total = "total_ms"
    /// Safety was asked about an action → it gave its verdict.
    case verdict = "verdict_ms"
    /// Hands was asked which permission prompts are on screen → it answered.
    case promptRead = "prompt_read_ms"
}
