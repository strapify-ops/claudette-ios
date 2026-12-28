import XCTest

// The reply box on the screen, in the demo: a finger on the text keeps the keyboard, a swipe down closes it.
// Run on a simulator: xcodebuild test -scheme Claudette -destination "id=..."
final class ReplyBoxTests: XCTestCase {
    private let app = XCUIApplication()
    private var box: XCUIElement { app.textViews.firstMatch }
    private let words = "Please fix the rounding first, then run all the tests again and tell me which ones still fail after that."

    override func setUp() {
        app.launchArguments = ["-demoMode", "YES"]
        app.launch()
        let row = app.staticTexts["Fix checkout rounding bug"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(box.waitForExistence(timeout: 10))
    }

    func testSelectionHandlesKeepTheKeyboard() {
        write(words)
        let the = select("the")
        drag(from: CGPoint(x: the.end.midX, y: the.end.maxY + 4), down: 48)
        expect(open: true, "end handle, two lines down")
        _ = select("the")
        drag(from: CGPoint(x: the.start.midX, y: the.start.minY - 4), down: 44)
        expect(open: true, "start handle, two lines down")

        // The knobs of the first and last line stick out of the box. They have to work there too.
        _ = select("the")
        drag(from: CGPoint(x: the.start.midX, y: the.start.minY - 13), down: 50)
        expect(open: true, "start handle, held by the part above the box")
        expectMoved(from: "the")
        write("Yes please")
        let please = select("please")
        drag(from: CGPoint(x: please.end.midX, y: please.end.maxY + 13), to: CGPoint(x: caret(1).midX, y: please.end.maxY + 28))
        expect(open: true, "end handle, held by the part below the box")
        expectMoved(from: "please")
    }

    func testCursorAndScrollingKeepTheKeyboard() {
        write(words)
        let r = caret(index("rounding"))
        point(r.midX, r.midY).tap()
        sleep(2)
        drag(from: CGPoint(x: r.midX, y: r.midY), down: 44, hold: 0.2)
        expect(open: true, "cursor, two lines down")
        let f = caret(index("fix") + 1)
        drag(from: CGPoint(x: f.midX, y: f.midY), down: 44, hold: 0.9)
        expect(open: true, "long press, then two lines down")
        write((1...14).map(String.init).joined(separator: "\n"))
        drag(from: CGPoint(x: 90, y: 40), down: 80, hold: 0)
        expect(open: true, "long text, pulled down to read its beginning")
        write("/")
        let row = app.buttons["cmd-context"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let c = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        c.press(forDuration: 0, thenDragTo: c.withOffset(CGVector(dx: 4, dy: 90)), withVelocity: .slow, thenHoldForDuration: 0)
        expect(open: true, "list of commands, pulled down")
    }

    func testSwipesDownCloseTheKeyboard() {
        write(words)
        let fix = caret(index("fix") + 1), end = caret(words.count)
        for speed in [XCUIGestureVelocity.fast, .slow] {
            drag(from: CGPoint(x: fix.midX, y: fix.midY), down: 90, hold: 0, speed: speed)
            expect(open: false, "swipe on the text, speed \(speed.rawValue)")
        }
        let plus = app.buttons["Add"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        plus.press(forDuration: 0, thenDragTo: plus.withOffset(CGVector(dx: 5, dy: 80)), withVelocity: .fast, thenHoldForDuration: 0)
        expect(open: false, "swipe on the plus")
        _ = select("the")
        drag(from: CGPoint(x: end.midX, y: end.midY), down: 80, hold: 0, speed: .fast)
        expect(open: false, "swipe on the text far from the selected word")
        write("Yes please")
        let cursor = caret(10)
        drag(from: CGPoint(x: cursor.midX, y: cursor.midY), down: 90, hold: 0, speed: .fast)
        expect(open: false, "swipe on a short text")
    }

    // MARK: helpers

    private var text: String { box.value as? String ?? "" }
    private var written = ""

    private var isKeyboardOpen: Bool { box.value(forKey: "hasKeyboardFocus") as? Bool == true }

    private func write(_ new: String) {
        openKeyboard()
        // The first shortcut after the start gets lost now and then.
        for _ in 0..<3 where !text.isEmpty {
            box.typeKey("a", modifierFlags: .command)
            box.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        box.typeText(new)
        XCTAssertEqual(text, new)
        written = new
    }

    private func openKeyboard() {
        if isKeyboardOpen { return }
        box.tap()
        sleep(1)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        box.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private func index(_ word: String) -> Int { (written as NSString).range(of: word).location }

    // Where the cursor stands before a letter: the same text is laid out here once more.
    private func caret(_ index: Int) -> CGRect {
        let v = UITextView(frame: CGRect(origin: .zero, size: box.frame.size))
        v.font = .preferredFont(forTextStyle: .body)
        v.textContainerInset = UIEdgeInsets(top: 8, left: 2, bottom: 8, right: 2)
        v.isScrollEnabled = false
        v.text = written
        v.layoutIfNeeded()
        return v.caretRect(for: v.position(from: v.beginningOfDocument, offset: index)!)
    }

    private func select(_ word: String) -> (start: CGRect, end: CGRect) {
        openKeyboard()
        let a = caret(index(word)), b = caret(index(word) + word.count)
        point((a.midX + b.midX) / 2, a.midY).doubleTap()
        sleep(1)
        return (a, b)
    }

    private func drag(from a: CGPoint, down: CGFloat, hold: TimeInterval = 0.15, speed: XCUIGestureVelocity = .slow) {
        drag(from: a, to: CGPoint(x: a.x + 6, y: a.y + down), hold: hold, speed: speed)
    }

    private func drag(from a: CGPoint, to b: CGPoint, hold: TimeInterval = 0.15, speed: XCUIGestureVelocity = .slow) {
        openKeyboard()
        point(a.x, a.y).press(forDuration: hold, thenDragTo: point(b.x, b.y), withVelocity: speed, thenHoldForDuration: hold > 0 ? 0.5 : 0)
    }

    private func expect(open: Bool, _ what: String, line: UInt = #line) {
        sleep(1)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = what
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(isKeyboardOpen, open, "keyboard open after: \(what)", line: line)
    }

    // The handle went along with the finger: what a letter replaces now is no longer just the word.
    private func expectMoved(from word: String, line: UInt = #line) {
        guard isKeyboardOpen else { return XCTFail("the keyboard is closed", line: line) }
        let onlyWord = (written as NSString).replacingCharacters(in: (written as NSString).range(of: word), with: "x")
        box.typeText("x")
        XCTAssertNotEqual(text, onlyWord, "the handle did not move", line: line)
        XCTAssertNotEqual(text, written, line: line)
        written = text
    }
}
