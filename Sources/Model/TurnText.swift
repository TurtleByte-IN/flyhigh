import Foundation

/// Writes the text the model is sent with one turn. The line names are the ones `SystemPrompt`
/// explains; the two change together.
enum TurnText {
    static func render(_ turn: TurnInput) -> String {
        var lines: [String] = []
        if let frame = turn.frame {
            lines.append("Frame: \(frame.pixelWidth)x\(frame.pixelHeight) pixels")
        } else {
            lines.append("Frame: none")
        }
        if let clock = turn.clock {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = clock.timeZone
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: clock.now)
            let offset = clock.timeZone.secondsFromGMT(for: clock.now)
            let sign = offset < 0 ? "-" : "+"
            lines.append("Date: \(pad(parts.year, 4))-\(pad(parts.month, 2))-\(pad(parts.day, 2))")
            lines.append(
                "Time: \(pad(parts.hour, 2)):\(pad(parts.minute, 2)):\(pad(parts.second, 2)) "
                    + "\(sign)\(pad(abs(offset) / 3600, 2)):\(pad(abs(offset) / 60 % 60, 2))"
            )
            lines.append("Monotonic time: \(seconds(clock.monotonicSeconds))")
            if let frame = turn.frame {
                lines.append("Frame time: \(seconds(frame.capturedAt))")
            }
            if let roundTrip = clock.roundTripMilliseconds {
                lines.append("Round-trip time: \(Int(roundTrip.rounded())) ms")
            }
        }
        lines.append("Held: \(turn.heldKeys.isEmpty ? "none" : turn.heldKeys.joined(separator: " "))")
        if !turn.confirmed.isEmpty {
            lines.append("Confirmed commands:")
            lines.append(contentsOf: turn.confirmed.map { "\($0.line) -> \($0.result)" })
        }
        if !turn.liveMap.isEmpty {
            lines.append("Live map:")
            lines.append(contentsOf: turn.liveMap)
        }
        if !turn.instruction.isEmpty {
            lines.append("Request: \(turn.instruction)")
        }
        return lines.joined(separator: "\n")
    }

    private static func pad(_ value: Int?, _ width: Int) -> String {
        let digits = String(value ?? 0)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// Seconds with millisecond precision, independent of the user's locale.
    private static func seconds(_ value: Double) -> String {
        let thousandths = Int64((value * 1000).rounded())
        return "\(thousandths / 1000).\(pad(Int(thousandths % 1000), 3))"
    }
}
