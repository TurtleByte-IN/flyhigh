import Testing

@testable import AppShortcut

@MainActor
@Suite struct ShortcutClaimTests {
    /// A script of what the app meets when it starts.
    final class World {
        var free = true
        var helperHolds = false
        /// The helper lets go after this many claims. Nil: it never answers.
        var claimsUntilRelease: Int? = 1
        var claims = 0
        var helperEnded = false
        var paused = 0.0
    }

    private func claim(in world: World) -> ShortcutClaim {
        ShortcutClaim(
            hold: { world.free },
            helperHolds: { world.helperHolds },
            postClaim: {
                world.claims += 1
                if world.claims == world.claimsUntilRelease {
                    world.helperHolds = false
                    world.free = true
                }
            },
            endHelper: {
                world.helperEnded = true
                world.helperHolds = false
                world.free = true
            },
            pause: { world.paused += $0 }
        )
    }

    @Test func takesAFreeShortcutWithoutAskingAnyone() {
        let world = World()
        #expect(claim(in: world).take())
        #expect(world.claims == 0)
        #expect(world.paused == 0)
    }

    @Test func asksTheHelperToLetGo() {
        let world = World()
        world.free = false
        world.helperHolds = true
        #expect(claim(in: world).take())
        #expect(world.claims == 1)
        #expect(!world.helperEnded)
        #expect(world.paused <= 0.01)
    }

    @Test func leavesAShortcutAnotherAppHoldsAloneAndDoesNotWait() {
        let world = World()
        world.free = false
        #expect(!claim(in: world).take())
        #expect(world.claims == 0)
        #expect(!world.helperEnded)
        #expect(world.paused == 0)
    }

    @Test func saysTheClaimAgainForAHelperThatWasStillStarting() {
        let world = World()
        world.free = false
        world.helperHolds = true
        world.claimsUntilRelease = 3
        #expect(claim(in: world).take())
        #expect(world.claims == 3)
        #expect(!world.helperEnded)
    }

    @Test func endsAHelperThatNeverAnswers() {
        let world = World()
        world.free = false
        world.helperHolds = true
        world.claimsUntilRelease = nil
        #expect(claim(in: world).take())
        #expect(world.paused >= 0.99)
    }

    @Test func reportsAnotherAppWhenTheHelperLetGoButTheShortcutIsStillRefused() {
        let world = World()
        world.free = false
        world.helperHolds = true
        let claim = ShortcutClaim(
            hold: { false },
            helperHolds: { world.helperHolds },
            postClaim: { world.helperHolds = false },
            endHelper: { world.helperEnded = true },
            pause: { _ in }
        )
        #expect(!claim.take())
        #expect(!world.helperEnded)
    }
}
