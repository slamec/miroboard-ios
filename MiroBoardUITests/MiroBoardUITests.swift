import XCTest

/// Walks through the app in the iPad simulator and saves screenshots along the way.
final class MiroBoardUITests: XCTestCase {
    private var app: XCUIApplication!
    private var step = 0

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication()
        app.launchArguments = ["-uitest"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
    }

    private func snap(_ name: String) {
        step += 1
        let shot = app.screenshot()
        let a = XCTAttachment(screenshot: shot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(String(format: "%02d-%@.png", step, name))
            try? shot.pngRepresentation.write(to: url)
        }
    }

    /// Taps a toolbar button by its position on screen (Apple's pen palette window sits over the
    /// board, which makes the accessibility check think the toolbar is covered).
    private func press(_ id: String) {
        let b = app.buttons[id].firstMatch
        XCTAssertTrue(b.waitForExistence(timeout: 5), "button \(id)")
        b.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Presses keys on the on-screen keyboard, one by one.
    private func typeOnKeyboard(_ text: String) {
        let kb = app.keyboards.firstMatch
        guard kb.waitForExistence(timeout: 5) else { XCTFail("no keyboard"); return }
        for ch in text {
            let key = ch == " " ? kb.keys["space"] : (kb.keys[String(ch)].exists ? kb.keys[String(ch)] : kb.keys[String(ch).uppercased()])
            if key.exists { key.tap() } else { XCTFail("no key \(ch)") }
        }
    }

    private func tapMenuItem(_ title: String) {
        let b = app.buttons[title].firstMatch
        if b.waitForExistence(timeout: 3) { b.tap(); return }
        let any = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        if any.waitForExistence(timeout: 2) { any.tap() } else { XCTFail("menu item \(title) missing") }
    }

    func testTour() throws {
        XCTAssertTrue(app.staticTexts["Getting started"].waitForExistence(timeout: 10), "sample board card")
        sleep(1)
        snap("library")

        // Open the sample board.
        app.staticTexts["Getting started"].firstMatch.tap()
        XCTAssertTrue(app.buttons["back"].waitForExistence(timeout: 10), "board opened")
        sleep(2)
        snap("sample-board")

        // Draw with a finger (the simulator has no Pencil).
        press("more")
        tapMenuItem("Draw with Finger")
        sleep(1)
        let win = app.windows.firstMatch
        let a = win.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.72))
        let b = win.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.80))
        a.press(forDuration: 0.1, thenDragTo: b)
        let c = win.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.86))
        let d = win.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.66))
        c.press(forDuration: 0.1, thenDragTo: d)
        sleep(1)
        snap("drawing")
        XCTAssertTrue(app.buttons["tb-Undo"].firstMatch.isEnabled, "undo is available after drawing")

        // Add a sticky note and type into it.
        press("add")
        tapMenuItem("Sticky Note")
        sleep(2)
        snap("note-before-typing")
        typeOnKeyboard("hello from the simulator")
        sleep(1)
        snap("note")

        // Add a shape.
        press("add")
        tapMenuItem("Shape")
        tapMenuItem("Star")
        sleep(1)
        snap("shape")

        // Background lines.
        press("more")
        tapMenuItem("Lines")
        sleep(1)
        snap("lines")

        // Back to the library: the preview shows the new work.
        press("back")
        sleep(2)
        snap("library-after")

        // A new folder.
        app.buttons["newFolder"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Work")
        app.alerts.buttons["Create"].tap()
        sleep(1)
        snap("folder")

        // A new board, opened straight away.
        app.buttons["newBoard"].tap()
        XCTAssertTrue(app.buttons["back"].waitForExistence(timeout: 5))
        sleep(1)
        snap("new-board")
        press("back")
        sleep(1)
        XCTAssertTrue(app.staticTexts["Untitled"].waitForExistence(timeout: 5), "new board listed in the folder")
        snap("folder-with-board")
    }
}

extension XCUIElement {
    var hasKeyboardFocusSafe: Bool { (value(forKey: "hasKeyboardFocus") as? Bool) ?? false }
}
