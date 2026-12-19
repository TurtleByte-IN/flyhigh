import Safety

/// Tells a correction of the running task from a new command, for what the user says while a
/// task runs. A correction starts with a word for "no" ("No, open Mail instead", "Wait, …");
/// anything else is a new command and waits its turn. When in doubt, it is a new command: a
/// command queued by mistake runs after the task, where a correction taken by mistake would
/// change it. The words are `SpokenAnswer`'s, in every language it lists.
enum SpokenCorrection {
    /// Whether what was said corrects the running task.
    static func corrects(_ text: String) -> Bool {
        if let first = SpokenStop.said(in: text).first, SpokenAnswer.noWords.contains(first) { return true }
        let trimmed = String(text.drop { !$0.isLetter })
        return SpokenAnswer.noUnspaced.contains(where: trimmed.hasPrefix)
    }
}
