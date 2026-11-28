import XCTest

/// End to end against the dev server (scripts/dev-server.sh start): sign in, browse, download,
/// play, bookmarks, the Queue, a podcast's settings, Search, Settings, sign out. Server and account come from TEST_RUNNER_ABS_TEST_URL /
/// _USERNAME / _PASSWORD, defaulting to the dev server's.
@MainActor
final class CabsUITests: XCTestCase {
    private var app: XCUIApplication!
    private let environment = ProcessInfo.processInfo.environment
    private var serverURL: String { environment["ABS_TEST_URL"] ?? "http://localhost:13378" }
    private var username: String { environment["ABS_TEST_USERNAME"] ?? "root" }
    private var password: String { environment["ABS_TEST_PASSWORD"] ?? "cabs-dev-password" }

    override func setUp() async throws {
        continueAfterFailure = false
        let reachable = try? await URLSession.shared.data(from: URL(string: serverURL + "/healthcheck")!)
        try XCTSkipIf(reachable == nil, "No Audiobookshelf server at \(serverURL); start scripts/dev-server.sh")
        app = XCUIApplication()
        app.launch()
    }

    func testSignInBrowsePlayQueueSearchAndSignOut() throws {
        signOutIfNeeded()

        // Connect: server first, then the account.
        let address = app.textFields["Server address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText(serverURL + "\n") // the keyboard's Continue key; the screen's button has the same name
        XCTAssertTrue(app.staticTexts["Found"].waitForExistence(timeout: 10))
        attachScreenshot("connect")

        let user = app.textFields["Username"]
        user.tap()
        user.typeText(username)
        let secret = app.secureTextFields["Password"]
        secret.tap()
        secret.typeText(password)
        app.buttons["Sign in"].tap()
        dismissSavePasswordPrompt()

        // Queue, the first tab: what is in progress on the server is already in it.
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pride and Prejudice")).firstMatch.waitForExistence(timeout: 15))
        attachScreenshot("queue-after-sign-in")

        // Library: the podcasts or the books, A–Z. Podcasts come first.
        app.tabBars.buttons["Library"].tap()
        let pride = app.buttons["Pride and Prejudice, Jane Austen"].firstMatch
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Field Notes Radio")).firstMatch
        // (The choice is remembered, so an earlier run may have left it on Books.)
        XCTAssertTrue(app.buttons["Podcasts"].waitForExistence(timeout: 15))
        app.buttons["Podcasts"].tap()
        XCTAssertTrue(show.waitForExistence(timeout: 15))
        XCTAssertFalse(pride.exists, "only podcasts")
        attachScreenshot("library")
        app.buttons["Books"].tap()
        XCTAssertTrue(pride.waitForExistence(timeout: 5))
        XCTAssertFalse(show.exists, "only books")

        // Book detail, then play: the mini player appears.
        pride.tap()
        XCTAssertTrue(app.staticTexts["Chapters"].waitForExistence(timeout: 10))

        // It is in the Queue, so it was downloaded without asking (a background transfer).
        // Play: the mini player appears.
        XCTAssertTrue(app.descendants(matching: .any)["Downloaded"].firstMatch.waitForExistence(timeout: 30))
        // The book has progress, so its button says Resume; "Play" is also on the bar above the tabs.
        let play = app.buttons["Resume"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        let miniPlayer = app.buttons["Open player, Pride and Prejudice"].firstMatch
        XCTAssertTrue(miniPlayer.waitForExistence(timeout: 15))
        attachScreenshot("book-playing")

        // Full player: pause, close.
        miniPlayer.tap()
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        attachScreenshot("player")
        pause.tap()

        // Bookmarks: add one where we are, then remove it.
        app.buttons["Bookmarks"].tap()
        let addBookmark = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Add bookmark at")).firstMatch
        XCTAssertTrue(addBookmark.waitForExistence(timeout: 5))
        addBookmark.tap()
        let removeBookmark = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Remove bookmark")).firstMatch
        XCTAssertTrue(removeBookmark.waitForExistence(timeout: 10))
        attachScreenshot("bookmarks")
        removeBookmark.tap()
        XCTAssertTrue(app.staticTexts["No bookmarks in this book yet."].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
        // Swiping the player down closes it, like its button. From the cover: the top is the page picker.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(app.buttons["Close player"].waitForNonExistence(timeout: 5))
        miniPlayer.tap()
        XCTAssertTrue(app.buttons["Close player"].waitForExistence(timeout: 5))
        app.buttons["Close player"].tap()
        app.navigationBars.buttons["Library"].tap() // back to the Library list
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))

        // A podcast: its own settings, and its episodes.
        app.buttons["Podcasts"].tap()
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        show.tap()
        XCTAssertTrue(app.buttons["Newest"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "The Night Ferry")).firstMatch.waitForExistence(timeout: 10))
        attachScreenshot("podcast")
        app.buttons["Show Settings"].tap()
        XCTAssertTrue(app.staticTexts["New episodes go to"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Playback speed"].exists)
        XCTAssertTrue(app.staticTexts["Skip intro"].exists)
        app.buttons["Done"].tap()
        app.navigationBars.buttons["Library"].tap()

        // Queue: what's playing is on top.
        app.tabBars.buttons["Queue"].tap()
        let queued = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pride and Prejudice")).firstMatch
        XCTAssertTrue(queued.waitForExistence(timeout: 10))
        // Tapping an entry opens its actions; it doesn't start playing.
        queued.tap()
        XCTAssertTrue(app.buttons["Remove from Queue"].waitForExistence(timeout: 5))
        attachScreenshot("queue")
        queued.tap()
        // An episode's chevron opens its page, and the podcast named there opens the podcast.
        app.buttons["Details for Ep. 216: The Night Ferry"].tap()
        let podcastLink = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Field Notes Radio")).firstMatch
        XCTAssertTrue(podcastLink.waitForExistence(timeout: 5))
        podcastLink.tap()
        XCTAssertTrue(app.buttons["Show Settings"].waitForExistence(timeout: 5), "the podcast's page, not the episode's again")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(podcastLink.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(queued.waitForExistence(timeout: 5))

        // Inbox: loads (empty right after the first sign-in).
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.navigationBars["Inbox"].waitForExistence(timeout: 10))
        attachScreenshot("inbox")

        // Search: finds podcasts to add to the server (asks the directory, so no search is run here).
        app.tabBars.buttons["Search"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Find podcasts"].waitForExistence(timeout: 5))
        attachScreenshot("search")

        // Settings, then sign out: back to Connect.
        app.tabBars.buttons["Library"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Playback"].waitForExistence(timeout: 5))
        // What is in the Queue is on the device, and listed here.
        XCTAssertTrue(app.staticTexts["Downloads"].exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pride and Prejudice")).firstMatch.waitForExistence(timeout: 5), "the download is listed")
        attachScreenshot("settings")
        app.buttons["Sign out"].tap()
        XCTAssertTrue(app.textFields["Server address"].waitForExistence(timeout: 15))
    }

    /// A previous run may have left the app signed in.
    private func signOutIfNeeded() {
        let library = app.tabBars.buttons["Library"]
        guard library.waitForExistence(timeout: 3) else { return }
        library.tap()
        app.buttons["Settings"].tap()
        app.buttons["Sign out"].tap()
    }

    /// iOS may offer to save the password after signing in.
    private func dismissSavePasswordPrompt() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Not Now", "Never for This Website"] where springboard.buttons[label].waitForExistence(timeout: 2) {
            springboard.buttons[label].tap()
            return
        }
    }

    private func attachScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
