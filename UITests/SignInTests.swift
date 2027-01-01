import XCTest

// Claude signed out on the PC, in the demo: the card in the list and in a session, and what its button does.
// Run on a simulator: xcodebuild test -scheme Claudette -destination "id=..."
final class SignInTests: XCTestCase {
    private let app = XCUIApplication()
    private var button: XCUIElement { app.buttons["pc-sign-in"].firstMatch }

    private func open(_ state: String) {
        app.launchArguments = ["-demoMode", "YES", "-demoLogin", state]
        app.launch()
        XCTAssertTrue(app.staticTexts["Fix checkout rounding bug"].firstMatch.waitForExistence(timeout: 40))
    }
    private func menu() { app.buttons["More"].firstMatch.tap() }
    private func keep(_ name: String) { let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }

    func testSignedOut() {
        open("out")
        XCTAssertTrue(button.waitForExistence(timeout: 10), "card in the list")
        XCTAssertTrue(app.staticTexts["Claude on your PC is signed out"].exists)
        XCTAssertTrue(app.staticTexts["Nothing runs until you sign in again. 2 messages are waiting and go out by themselves after that."].exists)
        XCTAssertFalse(app.staticTexts["demo"].exists, "the PC's own line is not shown twice")
        let row = app.staticTexts["Fix checkout rounding bug"].firstMatch
        XCTAssertGreaterThanOrEqual(row.frame.minY, button.frame.maxY, "the list starts below the card")
        keep("list-out")
        app.swipeUp()
        XCTAssertTrue(button.isHittable, "still in view after scrolling")
        button.tap()
        XCTAssertTrue(app.staticTexts["Nothing to open"].waitForExistence(timeout: 10), "the PC's answer shows in the list")
        keep("list-answer")
        app.buttons["Dismiss"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Nothing to open"].waitForNonExistence(timeout: 5))
        row.tap()
        let box = app.textViews.firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        XCTAssertTrue(button.waitForExistence(timeout: 5), "one line above the message box")
        XCTAssertLessThanOrEqual(button.frame.maxY, box.frame.minY + 1, "it does not cover the box")
        keep("session-out")
        XCTAssertTrue(app.staticTexts["This session stopped halfway"].exists, "the session says that it broke off")
        let before = box.value as? String   // a draft an earlier run left in the box stays there, as it should
        box.tap(); box.typeText("Hello")
        XCTAssertTrue(button.isHittable, "above the keyboard too")
        keep("session-out-keyboard")
        let typed = box.value as? String
        XCTAssertNotEqual(typed, before, "the letters arrive")
        let go = app.buttons["Continue"].firstMatch
        XCTAssertTrue(go.isHittable)
        go.tap()
        XCTAssertTrue(app.staticTexts["Continue where you stopped."].waitForExistence(timeout: 10), "Continue sends it")
        XCTAssertTrue(go.waitForNonExistence(timeout: 5), "and cannot be pressed twice")
        XCTAssertEqual(box.value as? String, typed, "what was typed stays")
        keep("session-continued")
    }

    func testSoonAndPayment() {
        open("soon")
        XCTAssertTrue(app.staticTexts["Claude on your PC wants a new sign-in"].waitForExistence(timeout: 10))
        keep("list-soon")
        menu()
        let on = app.buttons["Turn suggested replies back on"].firstMatch
        XCTAssertTrue(on.waitForExistence(timeout: 5), "in the menu while they are off")
        keep("list-menu")
        on.tap()
        XCTAssertTrue(app.staticTexts["Nothing to open"].waitForExistence(timeout: 10))
        app.buttons["Dismiss"].firstMatch.tap()
        app.staticTexts["Fix checkout rounding bug"].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(button.exists, "nothing in a session while everything still works")
        app.terminate()
        open("payment")
        XCTAssertTrue(app.staticTexts["Claude on your PC has a payment problem"].waitForExistence(timeout: 10))
        XCTAssertEqual(button.label, "Open PC")
        keep("list-payment")
    }

    func testSignedIn() {
        open("ok")
        sleep(4)
        XCTAssertFalse(button.exists, "no card")
        XCTAssertTrue(app.staticTexts["CodeBypass"].firstMatch.isHittable, "the title is not covered")
        keep("list-ok")
        menu()
        XCTAssertTrue(app.buttons["Popups on my PC"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Turn suggested replies back on"].exists, "not while they work")
    }
}
