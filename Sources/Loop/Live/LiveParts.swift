import Foundation
import Hands
import Model
import Safety

extension LoopSettings {
    /// The loop's settings for the model and the pointer the user chose.
    public init(model: ModelSettings, hands: HandsSettings) {
        self.init()
        scale = model.choice.coordinateScale
        provider = model.choice.providerID
        quiet = QuietPeriods(
            pointerMilliseconds: hands.pointerQuietMilliseconds, keyboardMilliseconds: hands.keyboardQuietMilliseconds,
            clickMilliseconds: hands.clickQuietMilliseconds
        )
        takesOverPointer = hands.takesOverPointer
    }
}

extension LoopParts {
    /// The parts of the real app: the screen, the hands, the overlay, the ears, the user's
    /// rules, and whichever engine the model setting names. Every setting is read when a task
    /// starts.
    @MainActor
    public static func live(
        eyes: ScreenEyes, hands: RealHands, showing: OverlayShowing, ears: RealEars? = nil,
        defaults: UserDefaults = .standard, keys: any ModelKeyStore = KeychainKeyStore()
    ) -> LoopParts {
        LoopParts(
            eyes: eyes, hands: hands, surroundings: RealSurroundings(), showing: showing,
            rules: rules(defaults), model: model(defaults, keys: keys), ears: ears
        )
    }

    /// The user's rules, read when a task starts.
    static func rules(_ defaults: UserDefaults) -> @Sendable () -> any SafetyRules {
        // UserDefaults is safe to use from any thread; the type is just not marked so.
        nonisolated(unsafe) let defaults = defaults
        return { LocalRules(settings: .load(from: defaults)) }
    }

    /// Whichever engine the model setting names, read when a task starts.
    static func model(_ defaults: UserDefaults, keys: any ModelKeyStore) -> @Sendable () throws -> LoopModel {
        nonisolated(unsafe) let defaults = defaults
        return {
            let model = ModelSettings.load(from: defaults)
            let hands = HandsSettings(defaults: defaults)
            let identity = (try? JSONEncoder().encode(model)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return LoopModel(
                engine: try Engines.engine(settings: model, keys: keys),
                settings: LoopSettings(model: model, hands: hands), identity: "\(identity)|\(hands)"
            )
        }
    }
}
