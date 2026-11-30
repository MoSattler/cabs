import Testing
@testable import CabsKit

@Suite struct ScrubbingTests {
    /// The first value goes to the player at once; the ones after it wait for that seek and are
    /// merged into the latest. The display shows the latest until the player is there.
    @Test func aDragSeeksOneStepAtATimeToItsLatestValue() {
        var scrub = Scrubbing()
        #expect(scrub.changed(to: 100, playerAt: 542) == 100)
        #expect(scrub.changed(to: 180, playerAt: 100) == nil)
        #expect(scrub.changed(to: 250, playerAt: 100) == nil)
        #expect(scrub.time == 250)
        #expect(scrub.arrived(at: 100) == 250)
        #expect(scrub.time == 250) // until the player is there
        #expect(scrub.start == 542)
        #expect(scrub.arrived(at: 250) == nil)
        #expect(scrub.time == nil)
        #expect(scrub.start == nil)
    }

    /// iOS 27: after a quick flick the slider may never say the drag ended, while its values
    /// keep coming. Nothing waits for that word, so the player still goes where the thumb is.
    @Test func noWordThatTheDragEndedIsNeeded() {
        var scrub = Scrubbing()
        #expect(scrub.changed(to: 716, playerAt: 235) == 716)
        #expect(scrub.changed(to: 761, playerAt: 716) == nil) // the thumb glides on after release
        #expect(scrub.arrived(at: 716) == 761)
        #expect(scrub.arrived(at: 761) == nil)
        #expect(scrub.time == nil)
        // The next drag starts a run of its own.
        #expect(scrub.changed(to: 0, playerAt: 765) == 0)
        #expect(scrub.start == 765)
    }

    /// A tap on the track or a VoiceOver step changes the value once.
    @Test func aSingleChangeSeeksAndHandsTheDisplayBack() {
        var scrub = Scrubbing()
        #expect(scrub.changed(to: 30, playerAt: 10) == 30)
        #expect(scrub.arrived(at: 30) == nil)
        #expect(scrub.time == nil)
    }

    /// Back where the run began: the last seek still lands, and the display is handed back.
    @Test func returningToTheFirstValueStillSettles() {
        var scrub = Scrubbing()
        #expect(scrub.changed(to: 60, playerAt: 0) == 60)
        #expect(scrub.changed(to: 90, playerAt: 60) == nil)
        #expect(scrub.changed(to: 60, playerAt: 60) == nil)
        #expect(scrub.arrived(at: 60) == nil)
        #expect(scrub.time == nil)
    }
}
