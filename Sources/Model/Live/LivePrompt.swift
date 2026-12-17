/// What a live session is told on top of `SystemPrompt.text`. The grammar itself is taught only
/// there; this adds how a request arrives when the model listens instead of being asked.
///
/// Like the system prompt, these texts never vary: what varies is sent as state.
enum LivePrompt {
    /// For a service that writes text (OpenAI Realtime).
    static let text = """
        LIVE SESSION
        - You stay connected. You hear the person, and you are sent pictures of their screen while \
        they ask and while you work.
        - What the person says is the Request. Reply with command lines only, as described above.
        - A message that starts with "Frame:" and holds no Request and no Confirmed commands is \
        state: the clock, the held keys and the live map as they are now. It asks for nothing.
        - A message with Confirmed commands tells you what ran. Carry on with the task from the \
        newest picture, or write done.
        - Speech that is not meant for you, or that you could not make out, gets no commands: \
        answer with one short say line, or with done alone.
        """

    /// For a service that can only speak and call functions (Gemini Live).
    static let functionText = """
        LIVE SESSION
        - You stay connected. You hear the person, and you see their screen about once a second \
        while they ask and while you work.
        - What the person says is the Request.
        - You cannot write. To act, call the function act and put the command lines in its \
        commands argument, one command per line, exactly as described above. say and done lines \
        go there too. Call act as soon as you know the first commands.
        - Never read a command aloud. Speak only when you must tell the person something, in one \
        short sentence; what you say is shown to them as text.
        - The result of act tells you what ran. Carry on with the task from what you see now, or \
        call act with done.
        - CURRENT STATE, below when present, is the clock, the held keys and the live map as they \
        are now.
        - Speech that is not meant for you, or that you could not make out, gets no commands.
        """
}
