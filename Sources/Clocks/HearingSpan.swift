/// The names of the stretches of time measured for hearing. The raw value is the name written
/// to bench output and logs.
public enum HearingSpan: String, Sendable, CaseIterable, Codable {
    /// The first sound of a request reached the microphone → its first words were handed out.
    case speechToFirstPartial = "speech_to_first_partial_ms"
    /// The last sound of a request reached the microphone → its final text was handed out.
    /// In open listening this includes the pause that ends the request.
    case speechEndToFinal = "speech_end_to_final_ms"
}
