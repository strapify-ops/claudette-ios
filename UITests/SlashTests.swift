import XCTest

// The "/" list of the reply box opens anywhere in a message, in the demo.
// Run on a simulator: xcodebuild test -scheme Claudette -destination "id=..."
final class SlashTests: XCTestCase {
    private let app = XCUIApplication()
    private var box: XCUIElement { app.textViews.firstMatch }
    private var text: String { box.value as? String ?? "" }
    private var isKeyboardOpen: Bool { box.value(forKey: "hasKeyboardFocus") as? Bool == true }

    override func setUp() {
        continueAfterFailure = false
        app.launchArguments = ["-demoMode", "YES"]
        app.launch()
    }

    // The short way through, also for the iPad, where each step takes ten times as long.
    func testInTheMiddle() {
        openSession()
        write("Please check this /sec")
        pick("security-review")
        XCTAssertEqual(text, "Please check this /security-review ")
        shot("reply, picked")
    }

    func testAnywhereInAReply() {
        openSession()
        everywhere("reply")
    }

    func testAnywhereInANewSession() {
        openNew()
        everywhere("new session")
    }

    // The + row puts a "/" where the cursor stands, or behind everything while the keyboard is away.
    func testSkillsInThePlusRow() {
        openSession()
        let plus = app.buttons["Add"].firstMatch, skills = app.buttons["Skills and commands"].firstMatch
        write("Check")
        plus.tap()
        XCTAssertTrue(skills.waitForExistence(timeout: 5)); XCTAssertTrue(skills.isEnabled)
        skills.tap()
        XCTAssertEqual(text, "Check /")
        pick("code-review")
        XCTAssertEqual(text, "Check /code-review ")
        box.typeText("first")
        cursor(before: "Check")
        let c = plus.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        c.press(forDuration: 0, thenDragTo: c.withOffset(CGVector(dx: 5, dy: 80)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertFalse(isKeyboardOpen)
        if !skills.exists { plus.tap() }      // on the Duo the swipe counts as a tap on the plus too
        skills.tap()
        XCTAssertEqual(text, "Check /code-review first /")
        shot("skills from the plus row, keyboard away")
        pick("security-review")
        XCTAssertEqual(text, "Check /code-review first /security-review ")
    }

    // What is being typed and the list are both in sight above the keyboard, however long the text is.
    func testNewSessionKeepsTheLineInSight() {
        openNew()
        write("Check /")
        XCTAssertTrue(row("code-review").waitForExistence(timeout: 10)); sleep(1)
        shot("new session, short text")
        inSight(lineEndsAt: box.frame.minY + 32, "short text")
        write((1...11).map { "line \($0)" }.joined(separator: "\n") + "\nand /")
        XCTAssertTrue(row("code-review").waitForExistence(timeout: 5)); sleep(1)
        shot("new session, long text")
        inSight(lineEndsAt: box.frame.maxY - 8, "long text")
        pick("code-review")
        XCTAssertTrue(text.hasSuffix("line 11\nand /code-review "))
        sleep(1); shot("new session, long text, picked")
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.isHittable, "title bar gone after picking")
        write("")
    }

    // A double tap on a word while the list is open: the Copy menu has to come and stay. A list that closes at that
    // moment moves the page, and half the time the menu went with it. (A simulator loses one tap now and then.)
    func testCopyMenuWithTheListOpen() {
        openNew()
        var stayed = 0
        for _ in 0..<5 {
            write(""); box.typeText("Check /")
            XCTAssertTrue(row("code-review").waitForExistence(timeout: 5))
            box.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 30, dy: 18)).doubleTap()
            _ = app.menuItems["Copy"].waitForExistence(timeout: 2); usleep(700_000)
            if app.menuItems["Copy"].exists { stayed += 1 }
            box.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.9)).tap(); sleep(1)
        }
        XCTAssertGreaterThanOrEqual(stayed, 4)
        write("")
    }

    private func inSight(lineEndsAt y: CGFloat, _ what: String, line: UInt = #line) {
        let first = row("code-review")
        XCTAssertTrue(first.isHittable, "list out of sight: \(what)", line: line)
        XCTAssertTrue(app.buttons["Cancel"].firstMatch.isHittable, "title bar gone: \(what)", line: line)
        XCTAssertLessThanOrEqual(y, first.frame.minY + 1, "the line being typed is covered: \(what)", line: line)
        XCTAssertGreaterThan(y, app.navigationBars.firstMatch.frame.maxY + 16, "the line being typed is above the screen: \(what)", line: line)
        if app.keyboards.firstMatch.exists { XCTAssertLessThanOrEqual(row("security-review").frame.maxY, app.keyboards.firstMatch.frame.minY + 1, "list under the keyboard: \(what)", line: line) }
    }

    private func everywhere(_ screen: String) {
        // At the start: everything.
        write("/")
        XCTAssertTrue(row("compact").waitForExistence(timeout: 10)); XCTAssertTrue(row("code-review").exists)
        box.typeText("comp"); pick("compact")
        XCTAssertEqual(text, "/compact ")

        // At the end of a sentence: the skills. The desktop's own commands only work at the start.
        write("Please check this /")
        XCTAssertTrue(row("code-review").waitForExistence(timeout: 5)); XCTAssertFalse(row("compact").exists)
        shot("\(screen), end of a sentence")
        box.typeText("sec"); pick("security-review")
        XCTAssertEqual(text, "Please check this /security-review ")
        XCTAssertFalse(row("security-review").exists, "the list stays open behind a finished name")
        box.typeText("and then /code"); pick("code-review")
        box.typeText("too")
        XCTAssertEqual(text, "Please check this /security-review and then /code-review too")

        // Between two words: the words around it stay, and the cursor ends up behind the name.
        write("Check today")
        cursor(before: "today")
        box.typeText("/sec"); pick("security-review")
        XCTAssertEqual(text, "Check /security-review today")
        box.typeText("X")
        XCTAssertEqual(text, "Check /security-review Xtoday")

        // On a line of its own, and before a word without a space.
        write("One thing\n/sec"); pick("security-review")
        XCTAssertEqual(text, "One thing\n/security-review ")
        write("please")
        cursor(before: "please")
        box.typeText("/"); pick("code-review")
        XCTAssertEqual(text, "/code-review please")

        // Not in these.
        for t in ["and/or", "open 24/7", "see https://a.b/c", "in /Users/me", "a / b", "no such /zzz"] {
            write(t); usleep(400_000)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cmd-'")).count, 0, "list open in: \(t)")
            XCTAssertFalse(app.staticTexts["No match. It is sent as typed."].exists, "note shown in: \(t)")
        }
        write("")
    }

    // MARK: helpers

    private func openSession() {
        let row = app.staticTexts["Fix checkout rounding bug"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(box.waitForExistence(timeout: 10))
    }

    private func openNew() {
        let new = app.buttons["New session"].firstMatch.exists ? app.buttons["New session"].firstMatch : app.buttons["New"].firstMatch
        XCTAssertTrue(new.waitForExistence(timeout: 30))
        new.tap()
        XCTAssertTrue(box.waitForExistence(timeout: 10))
    }

    private func row(_ name: String) -> XCUIElement { app.buttons["cmd-\(name)"] }

    private func pick(_ name: String, line: UInt = #line) {
        XCTAssertTrue(row(name).waitForExistence(timeout: 5), "not in the list: \(name), text: \(text)", line: line)
        row(name).tap()
    }

    private func write(_ new: String, line: UInt = #line) {
        if !isKeyboardOpen { box.tap(); sleep(1) }
        // A simulator loses "select all" now and then, so there is one delete for every letter.
        for _ in 0..<4 where !text.isEmpty && !text.hasPrefix("Reply") && !text.hasPrefix("What should") {
            box.typeKey("a", modifierFlags: .command)
            box.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count))
        }
        if !new.isEmpty { box.typeText(new); XCTAssertEqual(text, new, line: line) }
    }

    // A tap on the first letter of a word of a one-line text puts the cursor before it, as a finger does.
    private func cursor(before word: String) {
        let v = UITextView(frame: CGRect(origin: .zero, size: box.frame.size))
        v.font = .preferredFont(forTextStyle: .body)
        v.textContainerInset = UIEdgeInsets(top: 8, left: 2, bottom: 8, right: 2)
        v.text = text
        v.layoutIfNeeded()
        let r = v.caretRect(for: v.position(from: v.beginningOfDocument, offset: (text as NSString).range(of: word).location)!)
        box.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: r.midX + 2, dy: r.midY)).tap()
        sleep(1)
    }

    private func shot(_ name: String) {
        let s = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        s.name = name; s.lifetime = .keepAlways; add(s)
    }
}
