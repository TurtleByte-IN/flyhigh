import Foundation
import Model

extension LoopParts {
    /// The parts of a practice task in setup: the user's own model and rules, FlyHigh's real
    /// pointer and notes, and eyes and hands that know only the sample (`PracticeSurface`).
    /// The task loop is the same as for a real task; only what it sees and acts on differs.
    ///
    /// - Parameter base: answers what is true of the whole Mac: permission prompts on screen,
    ///   notifications, the permissions FlyHigh holds.
    public static func practice(
        surface: any PracticeSurface, hands: PracticeHands, showing: any Showing,
        base: any Surroundings = RealSurroundings(), defaults: UserDefaults = .standard,
        keys: any ModelKeyStore = KeychainKeyStore()
    ) -> LoopParts {
        let model = model(defaults, keys: keys)
        return LoopParts(
            eyes: PracticeEyes(surface: surface), hands: hands,
            surroundings: PracticeSurroundings(hands: hands, base: base), showing: showing,
            rules: rules(defaults),
            model: {
                var loop = try model()
                // The practice hands never move the Mac's pointer, whatever the setting says.
                loop.settings.takesOverPointer = false
                return loop
            }
        )
    }
}
