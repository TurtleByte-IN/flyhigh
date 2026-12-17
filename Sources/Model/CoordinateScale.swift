/// The scale a model writes its coordinates in. Plain data for the loop: `Model` hands out every
/// command line as the model wrote it and converts nothing.
public enum CoordinateScale: Sendable, Hashable {
    /// Whole pixels of the frame the model was sent, origin top left.
    case framePixels
    /// 0 to `extent` across the frame and 0 to `extent` down it, whatever the frame's size,
    /// origin top left.
    case normalized(extent: Int)

    /// The size of the space the model's coordinates lie in, for a frame of this many pixels.
    /// The loop builds its frame mapping with this size in place of the frame's own, so one
    /// mapping turns the model's clicks into screen points and the live map's boxes into the
    /// numbers the model is shown.
    public func space(pixelWidth: Int, pixelHeight: Int) -> (width: Int, height: Int) {
        switch self {
        case .framePixels: (pixelWidth, pixelHeight)
        case .normalized(let extent): (extent, extent)
        }
    }
}

extension ModelChoice {
    /// The scale this model writes coordinates in.
    ///
    /// Measured against the real services on 17 December 2026 with drawn buttons in frames of
    /// 800 by 500, 1280 by 720 and 1568 by 882 pixels, eight replies a model:
    /// - GPT-6.1 Terra and Gemini 4 Hydrogen (turn-based) and GPT-Realtime-2.1 answered in
    ///   frame pixels.
    /// - Gemini Live 1 answered on 0 to 1000 across and down, also when told to use pixels.
    ///   Google's models are trained to give positions "normalized to 0-1000"
    ///   (https://ai.google.dev/gemini-api/docs/image-understanding).
    ///
    /// Not measured, for want of a key: Claude Haiku 5.5. A model set by hand takes the scale
    /// measured for its provider and engine, which is an assumption until it is measured.
    public var coordinateScale: CoordinateScale {
        providerID == .google && engine == .alwaysListening ? .normalized(extent: 1000) : .framePixels
    }
}
