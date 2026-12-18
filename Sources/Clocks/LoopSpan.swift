/// The stretches of one turn of the task loop, as the loop bench prints them. All but
/// `sentToFirstAction` are measured inside the loop itself (`Loop.TurnTiming`), on the uptime
/// clock.
public enum LoopSpan: String, Sendable, CaseIterable, Codable {
    /// The turn began → the loop knew it was neither stopped nor handed to the user.
    case gate = "gate_ms"
    /// → the live map was read.
    case map = "map_ms"
    /// The map was read → the loop had its frame, encoded and with password fields masked, and
    /// the checks that run beside it were through: both permissions, and the permission prompts
    /// on screen. On a later turn this holds the wait for the screen to show what the last
    /// action did.
    case frameTake = "frame_take_ms"
    /// The frame was in hand → the request was handed to the engine: the map's lines written,
    /// the reply begun in Hands.
    case frameToAsk = "frame_to_ask_ms"
    /// The engine was asked → its first line arrived: the model's own time.
    case firstLine = "first_line_ms"
    /// The first line arrived → it was handed to Hands: parsed, described to Safety with what
    /// is true at that moment (front app, app under the point, the part showing, prompts), judged.
    case lineToHandOver = "line_to_hand_over_ms"
    /// Handed to Hands → the first input was posted or the first action sent.
    case handOverToAction = "hand_over_to_action_ms"
    /// The frame was in hand → the first action. The sum of the four before it.
    case frameToFirstAction = "frame_to_first_action_ms"
    /// The frame was in hand → the last action of the reply had finished.
    case frameToLastAction = "frame_to_last_action_ms"
    /// The turn began → the first action: everything, the frame included.
    case turnToFirstAction = "turn_to_first_action_ms"
    /// The task was sent → the first action of its first turn, measured by the bench around
    /// `TaskLoop.start`: with opening the screen, when it was not opened ahead of the task.
    case sentToFirstAction = "sent_to_first_action_ms"
    /// A spoken request: its last sound reached the microphone → the first action. Includes
    /// what tells that speech has ended (a pause in open listening) and, on the always-listening
    /// engine, the model's whole reply until its first line.
    case speechEndToFirstAction = "speech_end_to_first_action_ms"
    /// The next turn began → it had its frame: how long the loop waited to see the result.
    case nextFrame = "next_frame_ms"
}
