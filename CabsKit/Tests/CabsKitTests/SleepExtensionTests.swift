import Foundation
import Testing
@testable import CabsKit

@Suite struct SleepExtensionTests {
    private let stop = Date(timeIntervalSince1970: 1_000_000)

    @Test func theLockScreenSaysWhenItSleeps() {
        let timer = Player.SleepTimer.until(stop.addingTimeInterval(300), minutes: 5)
        #expect(timer.note(at: stop) == "💤 in 5 mins")
        // The minute it is in counts: 4:59 left is still "5 mins", as on Castro's.
        #expect(timer.note(at: stop.addingTimeInterval(1)) == "💤 in 5 mins")
        #expect(timer.note(at: stop.addingTimeInterval(61)) == "💤 in 4 mins")
        #expect(timer.note(at: stop.addingTimeInterval(290)) == "💤 in 1 min")
        #expect(Player.SleepTimer.endOfChapter.note(at: stop) == "💤 at the end of the chapter")
        #expect(Player.SleepTimer.off.note(at: stop) == nil)
    }

    @Test func playSoonAfterTheTimerStartsItAgain() {
        var sleep = SleepExtension()
        sleep.timerStopped(.minutes(15), at: stop)
        #expect(sleep.playPressed(at: stop.addingTimeInterval(30)) == .minutes(15))
        // Once: the next Play is an ordinary one.
        #expect(sleep.playPressed(at: stop.addingTimeInterval(40)) == nil)
    }

    @Test func endOfChapterIsExtendedToo() {
        var sleep = SleepExtension()
        sleep.timerStopped(.endOfChapter, at: stop)
        #expect(sleep.playPressed(at: stop.addingTimeInterval(5)) == .endOfChapter)
    }

    @Test func playMuchLaterIsANewSession() {
        var sleep = SleepExtension()
        sleep.timerStopped(.minutes(15), at: stop)
        #expect(sleep.playPressed(at: stop.addingTimeInterval(SleepExtension.window + 1)) == nil)
    }

    @Test func nothingToExtendWithoutATimerOrAfterForgetting() {
        var sleep = SleepExtension()
        #expect(sleep.playPressed(at: stop) == nil)
        sleep.timerStopped(.minutes(5), at: stop)
        sleep.forget()
        #expect(sleep.playPressed(at: stop.addingTimeInterval(1)) == nil)
    }
}
