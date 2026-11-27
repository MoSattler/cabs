import Foundation
import Testing
@testable import CabsKit

@Suite struct SleepExtensionTests {
    private let stop = Date(timeIntervalSince1970: 1_000_000)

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
