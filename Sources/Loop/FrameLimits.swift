import Model

/// The largest picture each provider takes as it is. A picture above the limit is shrunk by the
/// provider, or refused, and then the model's coordinates no longer lie in the picture FlyHigh
/// sent: every click would land beside its target. So the frame is captured small enough.
///
/// Read on 18 December 2026:
/// - OpenAI covers an image with 32 by 32 pixel patches, `ceil(width/32) × ceil(height/32)`.
///   With `detail: "original"` it keeps the image's size up to the model's patch budget, which
///   is 2,500 patches and 2,048 pixels an edge for the models with the smallest budget, and
///   shrinks it above that; above 30,000 patches the request is refused
///   (https://developers.openai.com/api/docs/guides/images-vision, "Patch-based image
///   tokenization"). The smallest budget is used for every OpenAI model: which budget a model
///   has is a table on that page, not something the API tells.
/// - Anthropic shrinks an image whose cost `ceil(width/28) × ceil(height/28)` is above the
///   model's visual token budget, 1,568 on the standard tier, or whose edge, padded to a
///   multiple of 28, is above 1,568 pixels
///   (https://platform.claude.com/docs/en/build-with-claude/vision-coordinates, "How Claude
///   resizes and pads images"). The standard tier is used for every Claude model, through a
///   key and through Claude Code alike.
/// - Google states no size above which Gemini shrinks or refuses a picture of a screen
///   (https://ai.google.dev/gemini-api/docs/image-understanding); a local server's limit is
///   its own. Neither is limited here.
public enum FrameLimits {
    /// Whether a provider takes a picture of this size without shrinking it.
    public static func fits(_ provider: ProviderID?, width: Int, height: Int) -> Bool {
        func cells(_ side: Int) -> Int { ((width + side - 1) / side) * ((height + side - 1) / side) }
        switch provider {
        case .openAI: return cells(32) <= 2500 && max(width, height) <= 2048
        case .anthropic, .claudeCode:
            let padded = (max(width, height) + 27) / 28 * 28
            return cells(28) <= 1568 && padded <= 1568
        case .google, .local, nil: return true
        }
    }

    /// The longest edge, no longer than `wanted`, at which a display of this native size fits
    /// the provider. The picture keeps the display's proportions.
    public static func longEdge(for provider: ProviderID?, nativeWidth: Int, nativeHeight: Int, wanted: Int) -> Int {
        let long = max(nativeWidth, nativeHeight), short = min(nativeWidth, nativeHeight)
        guard long > 0 else { return wanted }
        var edge = min(wanted, long)
        while edge > 64 {
            let other = Int((Double(short) * Double(edge) / Double(long)).rounded())
            // One pixel of slack for how the capture rounds the short edge.
            if fits(provider, width: edge, height: other + 1) { return edge }
            edge -= 4
        }
        return edge
    }
}
