/// What a model costs, in US dollars per million tokens, and the estimate made from it.
///
/// Prices were read from the vendors' own pages on 17 December 2026. They change; the
/// estimate is for the settings screen, not for billing.
/// - OpenAI: https://developers.openai.com/api/docs/models/gpt-6.1-terra ("Fast mode prices are
///   2x Standard"; cache writes 1.25x input for the default 30-minute lifetime).
/// - Anthropic: https://platform.claude.com/docs/en/build-with-claude/prompt-caching, "Pricing"
///   (5-minute cache writes, the lifetime FlyHigh uses).
/// - Google: https://aistudio.google.com/docs/pricing, Standard paid tier. Cache writes are not
///   charged apart from input until 12 January 2027.
struct Price: Sendable, Equatable {
    var input: Double
    var cachedInput: Double
    var cacheWrite: Double
    var output: Double

    func scaled(by factor: Double) -> Price {
        Price(
            input: input * factor, cachedInput: cachedInput * factor,
            cacheWrite: cacheWrite * factor, output: output * factor
        )
    }

    func cost(of usage: Usage) -> Double {
        (Double(usage.inputTokens) * input
            + Double(usage.cachedInputTokens) * cachedInput
            + Double(usage.cacheWriteTokens) * cacheWrite
            + Double(usage.outputTokens) * output) / 1_000_000
    }
}

enum Pricing {
    /// Standard prices by provider and model. A model served by the user's own machine is free.
    private static let table: [ProviderID: [String: Price]] = [
        .openAI: [
            "gpt-6.1-terra": Price(input: 1, cachedInput: 0.05, cacheWrite: 1.25, output: 5),
        ],
        .anthropic: [
            "claude-haiku-5-5": Price(input: 0.10, cachedInput: 0.01, cacheWrite: 0.125, output: 0.50),
            "claude-sonnet-5-5": Price(input: 2, cachedInput: 0.10, cacheWrite: 2.50, output: 10),
            "claude-opus-5-5": Price(input: 4, cachedInput: 0.20, cacheWrite: 5, output: 20),
        ],
        .google: [
            "gemini-4-hydrogen": Price(input: 1.50, cachedInput: 0.075, cacheWrite: 1.50, output: 7.50),
            "gemini-4-neon": Price(input: 3, cachedInput: 0.15, cacheWrite: 3, output: 15),
            "gemini-4-carbon": Price(input: 4, cachedInput: 0.20, cacheWrite: 4, output: 20),
        ],
    ]

    /// The estimated price of one reply, or `nil` when the model's prices are not in the table.
    /// `usage.serviceTier` is the tier the provider says it used: OpenAI answers `default` when
    /// it handled a Fast mode request at standard speed, and then charges the standard price.
    static func estimate(_ usage: Usage, provider: ProviderID, model: String) -> Double? {
        if provider == .local { return 0 }
        // Through Claude Code the user's plan pays, not a price per token: there is no estimate.
        if provider == .claudeCode { return nil }
        guard var price = table[provider]?[model] else { return nil }
        let prompt = usage.inputTokens + usage.cachedInputTokens + usage.cacheWriteTokens
        switch provider {
        case .openAI:
            if usage.serviceTier == "fast" || usage.serviceTier == "priority" { price = price.scaled(by: 2) }
            // "Prompts with more than 272K input tokens are priced at 2x input and cache rates
            // and 1.5x output for the full request."
            if prompt > 272_000 {
                price = Price(
                    input: price.input * 2, cachedInput: price.cachedInput * 2,
                    cacheWrite: price.cacheWrite * 2, output: price.output * 1.5
                )
            }
        case .anthropic:
            // Claude Haiku 5.5 costs five times as much "for prompts over 100,000 tokens".
            if model == "claude-haiku-5-5", prompt > 100_000 { price = price.scaled(by: 5) }
        case .google, .local, .claudeCode:
            break
        }
        return price.cost(of: usage)
    }
}
