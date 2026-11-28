import Testing
@testable import CabsKit

@Suite struct ScrubbingTests {
    @Test func dragShowsItsTimeAndSeeksOnRelease() {
        var scrub = Scrubbing()
        #expect(scrub.editing(true) == nil)
        #expect(scrub.changed(to: 100) == nil)
        #expect(scrub.changed(to: 250) == nil)
        #expect(scrub.time == 250)
        #expect(scrub.editing(false) == 250)
        #expect(scrub.time == 250) // until the player is there
        scrub.arrived(at: 250)
        #expect(scrub.time == nil)
    }

    /// The thumb settles after the finger lifts: those values go to the player too, and the
    /// display is handed back once the last of them has been reached.
    @Test func valuesAfterReleaseAreFollowedAndDontStick() {
        var scrub = Scrubbing()
        _ = scrub.editing(true)
        _ = scrub.changed(to: 1141)
        #expect(scrub.editing(false) == 1141)
        #expect(scrub.changed(to: 1152) == 1152)
        scrub.arrived(at: 1141)
        #expect(scrub.time == 1152)
        scrub.arrived(at: 1152)
        #expect(scrub.time == nil)
    }

    @Test func aNewDragKeepsTheDisplayWhileAnEarlierSeekLands() {
        var scrub = Scrubbing()
        _ = scrub.editing(true)
        _ = scrub.changed(to: 60)
        _ = scrub.editing(false)
        _ = scrub.editing(true)
        scrub.arrived(at: 60)
        #expect(scrub.time == 60)
        _ = scrub.changed(to: 90)
        #expect(scrub.editing(false) == 90)
        scrub.arrived(at: 90)
        #expect(scrub.time == nil)
    }

    /// A tap on the track or a VoiceOver step changes the value without a drag.
    @Test func aChangeWithoutADragSeeks() {
        var scrub = Scrubbing()
        #expect(scrub.changed(to: 30) == 30)
        scrub.arrived(at: 30)
        #expect(scrub.time == nil)
    }
}
