/// The names of what the engine bench measures, in milliseconds. Both engines are timed from
/// the same moment: the last sound of the spoken request, read from the recording.
public enum LiveSpan: String, Sendable, CaseIterable, Codable {
    /// The last sound of the request → the first whole command line arrived: when the hands
    /// could start.
    case speechEndToFirstCommand = "speech_end_to_first_command_ms"
    /// The last sound of the request → the reply ended.
    case speechEndToReplyEnd = "speech_end_to_reply_end_ms"
}
