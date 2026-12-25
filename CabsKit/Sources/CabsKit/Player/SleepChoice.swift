import SwiftUI

extension Player {
    /// The sleep timer's choices: minutes, or the end of the chapter.
    enum SleepChoice: Hashable {
        case off, minutes(Int), endOfChapter

        /// Castro's steps.
        static let steps = [5, 10, 15, 20, 30, 40, 50, 60]
    }

    var sleepChoice: SleepChoice {
        get {
            switch sleepTimer {
            case .off: .off
            case .endOfChapter: .endOfChapter
            case .until(_, let minutes): .minutes(minutes)
            }
        }
        set {
            switch newValue {
            case .off: setSleepTimer(.off)
            case .minutes(let minutes): setSleepTimer(.until(Date().addingTimeInterval(Double(minutes) * 60), minutes: minutes))
            case .endOfChapter: setSleepTimer(.endOfChapter)
            }
        }
    }
}

/// The timer's state; with minutes chosen, the time left, counting down as in Castro.
struct SleepCaption: View {
    let timer: Player.SleepTimer

    var body: some View {
        switch timer {
        case .off: Text("Sleep timer")
        case .endOfChapter: Text("Sleeps at the end of the chapter")
        case .until(let date, _): Text("Sleeps in ") + Text(timerInterval: Date.now...max(date, .now), countsDown: true)
        }
    }
}
