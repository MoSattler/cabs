import XCTest

/// End to end against the dev server (scripts/dev-server.sh start): sign in, browse, play,
/// the Queue, Search, sign out. Server and account come from TEST_RUNNER_ABS_TEST_URL /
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

        // Library: libraries, Continue listening, covers.
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["Audiobooks"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Continue listening"].waitForExistence(timeout: 10))
        attachScreenshot("library")

        // Book detail, then play: the mini player appears.
        let pride = app.buttons["Pride and Prejudice, Jane Austen"].firstMatch
        XCTAssertTrue(pride.waitForExistence(timeout: 10))
        pride.tap()
        XCTAssertTrue(app.staticTexts["Chapters"].waitForExistence(timeout: 10))
        let play = app.buttons.matching(NSPredicate(format: "label IN %@", ["Play", "Resume"])).firstMatch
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
        app.buttons["Close player"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap() // back to the Library grid
        XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 5))

        // Queue: what's playing is on top.
        app.tabBars.buttons["Queue"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Pride and Prejudice")).firstMatch.waitForExistence(timeout: 10))
        attachScreenshot("queue")

        // Inbox: loads (empty right after the first sign-in).
        app.tabBars.buttons["Inbox"].tap()
        XCTAssertTrue(app.staticTexts["Inbox"].waitForExistence(timeout: 10))
        attachScreenshot("inbox")

        // Search across libraries.
        app.tabBars.buttons["Search"].tap()
        let search = app.textFields["Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("sherlock\n") // Return closes the keyboard, which would cover the tab bar
        XCTAssertTrue(app.staticTexts["A Study in Scarlet"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Sherlock Holmes"].exists)
        attachScreenshot("search")

        // Settings, then sign out: back to Connect.
        app.tabBars.buttons["Library"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Playback"].waitForExistence(timeout: 5))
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
