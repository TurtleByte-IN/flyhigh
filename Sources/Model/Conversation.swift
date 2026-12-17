import Foundation

/// A picture as providers take it: base64 text, encoded once when the turn arrives.
struct EncodedImage: Sendable, Equatable {
    let mediaType: String
    let base64: String
}

/// One message of a conversation, in no provider's shape. Each provider maps it to its own.
struct Message: Sendable, Equatable {
    enum Role: Sendable { case user, assistant }
    enum Part: Sendable, Equatable {
        case text(String)
        case image(EncodedImage)
    }

    var role: Role
    var parts: [Part]
}

/// The turns of one task: what the model was sent and what it replied.
struct Conversation: Sendable {
    private struct Exchange: Sendable {
        var text: String
        var image: EncodedImage?
        var reply = ""
    }

    static let droppedFrameNote = "(The frame of this turn is no longer kept.)"

    private var exchanges: [Exchange] = []
    /// OpenAI only: the stored response the next request continues from, so only the new turn
    /// is sent, and how many turns that response has seen.
    private var chain: (id: String, turns: Int)?

    /// The stored response the newest turn can continue from. `nil` means the request carries
    /// the whole conversation.
    var chainID: String? { chain?.id }

    /// Adds the turn about to be sent and returns its place, for `end(at:reply:chainID:)`.
    ///
    /// Frames are dropped in batches: once more than twice `framesKept` are held, all but the
    /// newest `framesKept` go. Dropping one frame per turn would change the start of the
    /// conversation on every request and defeat the providers' prompt caches, which match by
    /// prefix.
    mutating func begin(_ turn: TurnInput, framesKept: Int) -> Int {
        // A turn that failed or was cancelled is not in the stored chain: send everything again.
        if let chain, chain.turns != exchanges.count { self.chain = nil }

        let image = turn.frame.map { EncodedImage(mediaType: $0.mediaType, base64: $0.data.base64EncodedString()) }
        exchanges.append(Exchange(text: TurnText.render(turn), image: image))

        let keep = max(1, framesKept)
        let held = exchanges.indices.filter { exchanges[$0].image != nil }
        if held.count > keep * 2 {
            for index in held.dropLast(keep) {
                exchanges[index].image = nil
                exchanges[index].text += "\n" + Self.droppedFrameNote
            }
            // The stored chain still holds the dropped frames, so a new one starts.
            chain = nil
        }
        return exchanges.count - 1
    }

    /// Adds a line the model wrote to a turn's reply.
    mutating func add(line: String, at index: Int) {
        guard exchanges.indices.contains(index) else { return }
        if !exchanges[index].reply.isEmpty { exchanges[index].reply += "\n" }
        exchanges[index].reply += line
    }

    /// Records how a turn ended. `chainID` is the provider's id for the finished response, when
    /// the next request can continue from it. For a turn that is no longer the newest, replaced
    /// while it ran, the chain is left alone.
    mutating func end(at index: Int, chainID: String?) {
        if index == exchanges.count - 1 {
            chain = chainID.map { ($0, exchanges.count) }
        }
    }

    /// The newest turn alone, for a route whose far side already holds the turns before it.
    func newest() -> Message {
        guard let exchange = exchanges.last else { return Message(role: .user, parts: []) }
        return Message(role: .user, parts: [.text(exchange.text)] + (exchange.image.map { [.image($0)] } ?? []))
    }

    /// What to send: the whole conversation, or only the newest turn when a stored chain holds
    /// the rest. Neighbouring messages of one role are merged, because a turn whose reply was
    /// empty (cancelled before any text) leaves two user turns in a row.
    func messages(continuingChain: Bool) -> [Message] {
        let sent = continuingChain && chain != nil ? exchanges.suffix(1) : exchanges[...]
        var messages: [Message] = []
        for (offset, exchange) in sent.enumerated() {
            var parts: [Message.Part] = [.text(exchange.text)]
            if let image = exchange.image { parts.append(.image(image)) }
            if messages.last?.role == .user {
                messages[messages.count - 1].parts += parts
            } else {
                messages.append(Message(role: .user, parts: parts))
            }
            if offset < sent.count - 1, !exchange.reply.isEmpty {
                messages.append(Message(role: .assistant, parts: [.text(exchange.reply)]))
            }
        }
        return messages
    }
}
