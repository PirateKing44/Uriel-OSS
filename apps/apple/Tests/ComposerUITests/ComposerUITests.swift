import XCTest

@MainActor
final class ComposerUITests: XCTestCase {
    func testPlusShowsOptionsWithKeyboardAndPreservesDraft() {
        let app = XCUIApplication()
        app.launch()
        let draft = app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap()
        draft.typeText("Keep this draft")
        app.buttons["composer.add"].tap()
        for title in ["Photos", "Camera", "Files", "host Mac Files", "Plan Mode", "Model and Mode…"] {
            XCTAssertTrue(app.buttons[title].waitForExistence(timeout: 3), "Missing \(title)")
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Composer menu with keyboard"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Camera"].tap()
        XCTAssertTrue(app.alerts["Composer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "No camera")).firstMatch.exists)
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(draft.value as? String, "Keep this draft")
    }

    func testPhotosAndFilesOpenTheirOwnPickersAfterMenuDismisses() {
        let app = XCUIApplication()
        app.launch()
        let add = app.buttons["composer.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        app.buttons["Photos"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 8))
        app.buttons["Cancel"].tap()
        // The picker slides away first; + is covered until it has gone.
        XCTAssertTrue(app.buttons["Cancel"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(add.waitForHittable(timeout: 5))
        add.tap()
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout: 5))
        app.buttons["Files"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 8))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    /// Photos opens on the first tap every time: with the keyboard up, after a
    /// Cancel, and after the picker is swiped away (which once left it blocked).
    func testPhotosOpensOnFirstTapEveryTimeWithKeyboardUp() {
        let app = XCUIApplication()
        app.launch()
        let draft = app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        let add = app.buttons["composer.add"]
        for round in 1 ... 3 {
            draft.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard up, round \(round)")
            add.tap()
            XCTAssertTrue(app.buttons["Photos"].waitForExistence(timeout: 3))
            app.buttons["Photos"].tap()
            let cancel = app.buttons["Cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 8), "Photos opened on the first tap, round \(round)")
            if round == 2 {
                // Swipe the sheet away instead of pressing Cancel.
                let top = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
                top.press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            } else {
                cancel.tap()
            }
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 5), "picker closed, round \(round)")
        }
    }

    /// In a long chat with the keyboard up (the screen recording of Dec 1: the
    /// + menu froze for 5 s after Photos), Photos opens on the first tap every
    /// time and leaves the keyboard alone. XCUITest's own queries take seconds
    /// on a screen this full, so timing is checked with screenshots instead
    /// (see the README), not here.
    func testPhotosOpensOnFirstTapInALongChatAndKeepsTheKeyboard() {
        let app = XCUIApplication()
        app.launchArguments += ["-UrielFixtureTranscript", "60"]
        app.launch()
        let draft = app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        let plus = app.buttons["composer.add"]
        draft.tap()
        draft.typeText("Yes. Also, before we build that out")
        for round in 1 ... 2 {
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "keyboard up, round \(round)")
            plus.tap()
            XCTAssertTrue(app.buttons["Photos"].waitForExistence(timeout: 5))
            app.buttons["Photos"].tap()
            let cancel = app.buttons["Cancel"]
            XCTAssertTrue(cancel.waitForExistence(timeout: 15), "Photos opened on the first tap, round \(round)")
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        }
        XCTAssertEqual(draft.value as? String, "Yes. Also, before we build that out")
    }

    /// Photos offers videos too, and one over 30 MB arrives as a smaller MP4.
    /// Needs a video over 30 MB in the simulator's library (see the README).
    func testPhotosAttachesALargeVideoAsASmallerMP4() throws {
        let app = XCUIApplication()
        app.launch()
        let plus = app.buttons["composer.add"]
        XCTAssertTrue(plus.waitForExistence(timeout: 10))
        plus.tap()
        app.buttons["Photos"].tap()
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 8))
        let video = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH[c] 'Video'")).firstMatch
        guard video.waitForExistence(timeout: 8) else {
            throw XCTSkip("No video in the simulator's library: xcrun simctl addmedia booted <video>")
        }
        // The grid is one element listing its items in order; the video is the
        // newest, the first cell.
        XCTAssertTrue(video.label.hasPrefix("Video"))
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.16)).tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label IN {'Add', 'Done'}")).firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove Video-' AND label ENDSWITH '.mp4'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 60), "the video is attached as a smaller MP4")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Composer with a picked video"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// The recent-photos row: focusing the box never asks for Photos access;
    /// one chip does, on a tap. Once allowed, the newest photos show and a tap
    /// attaches one as a chip (the same upload path as a picked photo).
    func testRecentPhotosAskOnlyOnTapThenAttachOnTap() throws {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .photos)
        // The strip is off by default (account menu > Recent Photos).
        app.launchArguments += ["-composer.recentPhotos.enabled", "YES"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let draft = app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap()

        let allow = app.buttons["composer.recentPhotos.allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 5), "one Show Recent Photos chip while access is undecided")
        XCTAssertFalse(springboard.alerts.firstMatch.waitForExistence(timeout: 2), "focusing the composer must not ask")

        allow.tap()
        let alert = springboard.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8), "the tap asks for access")
        let full = alert.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Allow Full'")).firstMatch
        if full.exists { full.tap() } else { alert.buttons.element(boundBy: alert.buttons.count - 1).tap() }

        let strip = app.descendants(matching: .any).matching(identifier: "composer.recentPhotos").firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 8), "the newest photos once access is granted")
        let photo = strip.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 8))
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "Composer with recent photos"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["URIEL_SHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("projects-composer-recent-photos.png"))
        }

        photo.tap()
        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove '")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "the tapped photo is attached")
    }

    // MARK: Long drafts (build 31: keyboard dictation, scrolling to edit)

    private func composer(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
    }

    /// The message box's state from the harness (`PasteAwareTextView.debugMetrics`).
    private func metrics(_ app: XCUIApplication) -> String {
        app.buttons["harness.metrics"].tap()
        return app.staticTexts["harness.composerMetrics"].label
    }

    /// Drags inside the message box from its top to its bottom, showing earlier lines.
    private func dragDown(in box: XCUIElement, times: Int) {
        for _ in 0..<times {
            let start = box.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            let end = box.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.1)
        }
    }

    /// A point in line `line` (1-based) of the box while it shows its first line.
    private func point(in box: XCUIElement, line: Int, x: CGFloat) -> XCUICoordinate {
        // 9 pt top inset, body lines of about 22 pt.
        box.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: 9 + 22 * (CGFloat(line) - 0.5)))
    }

    /// The keyboard's dictation, simulated: interim words as marked text, then
    /// committed, and results put straight into the text, while the screen
    /// re-renders. The box grows to its full height, then scrolls with the
    /// caret in view, and keeps every word.
    func testKeyboardDictationGrowsThenScrollsAndKeepsEveryWord() {
        let app = XCUIApplication()
        app.launch()
        let box = composer(app)
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        let oneLine = box.frame.height

        app.buttons["harness.dictate"].tap()
        let state = app.staticTexts["harness.dictationState"]
        let done = expectation(for: NSPredicate(format: "label == 'done'"), evaluatedWith: state)
        wait(for: [done], timeout: 90)

        let expected = (1...12).map { "Dictated sentence \($0) arrives in a burst like the keyboard mic sends it." }.joined(separator: " ")
        XCTAssertEqual(box.value as? String, expected, "the final text is what was dictated")
        let state1 = metrics(app)
        for flag in ["scrolls=1", "scrollEnabled=1", "atMax=1", "caretVisible=1", "composing=0"] {
            XCTAssertTrue(state1.contains(flag), "\(flag) missing from \(state1)")
        }
        XCTAssertGreaterThan(box.frame.height, oneLine * 3, "the box grew to its full height")
        XCTAssertTrue(box.isHittable)

        // Scrolls back to the first words with a drag inside the box.
        dragDown(in: box, times: 4)
        XCTAssertTrue(metrics(app).contains("top=1"), "the first line shows after dragging inside the box")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "dragging in the box must not put the keyboard away")
    }

    /// A 16-line draft: the box stops growing and scrolls inside. A drag in
    /// it shows the first line, without moving the chat or the keyboard, and
    /// a tap or a long press there puts the caret where it lands.
    func testLongDraftScrollsInsideTheComposerAndTheCaretCanBePlacedInTheFirstLine() {
        let app = XCUIApplication()
        app.launch()
        let box = composer(app)
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        let lines = (1...16).map { String(format: "Line %02d", $0) }
        box.typeText(lines.joined(separator: "\n"))
        XCTAssertEqual(box.value as? String, lines.joined(separator: "\n"))
        let typed = metrics(app)
        for flag in ["scrolls=1", "atMax=1", "caretVisible=1", "top=0"] {
            XCTAssertTrue(typed.contains(flag), "\(flag) missing from \(typed)")
        }
        let height = box.frame.height

        dragDown(in: box, times: 3)
        XCTAssertTrue(metrics(app).contains("top=1"), "a drag inside the box shows the first line")
        XCTAssertTrue(app.keyboards.firstMatch.exists, "the drag scrolled the box, not the keyboard away")
        XCTAssertEqual(box.frame.height, height, accuracy: 1, "the box keeps its height")

        // A tap at the start of the first line puts the caret there.
        point(in: box, line: 1, x: 1).tap()
        box.typeText("A")
        var edited = (box.value as? String ?? "").components(separatedBy: "\n")
        XCTAssertEqual(edited.count, 16)
        XCTAssertTrue(edited[0].contains("A") && edited[0].contains("01"), "tap edit landed in line 1: \(edited[0])")
        XCTAssertEqual(edited[1], "Line 02")
        XCTAssertEqual(edited[15], "Line 16")

        // A tap at the start of line 3 puts the caret there.
        point(in: box, line: 3, x: 1).tap()
        box.typeText("B")
        edited = (box.value as? String ?? "").components(separatedBy: "\n")
        XCTAssertTrue(edited[2].hasPrefix("B") && edited[2].contains("03"), "tap edit landed in line 3: \(edited.prefix(4))")

        // Touch and hold: the edit menu (Select, Select All) for selections.
        point(in: box, line: 2, x: 30).press(forDuration: 1.0)
        let selectAll = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Select All'")).firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 3), "touch and hold in the box shows the edit menu")
        // Touch, hold and slide: the loupe carries the caret along line 3.
        // (The Simulator's loupe moves the caret by the slide, within its line.)
        point(in: box, line: 3, x: 12).press(forDuration: 0.8, thenDragTo: point(in: box, line: 3, x: 40), withVelocity: .slow, thenHoldForDuration: 0.3)
        box.typeText("C")
        edited = (box.value as? String ?? "").components(separatedBy: "\n")
        let line3 = edited[2]
        XCTAssertTrue(line3.hasPrefix("B") && line3.contains("C") && line3.count == "BLine 03C".count, "loupe edit landed later in line 3: \(edited.prefix(4))")
        XCTAssertEqual(edited[15], "Line 16")
        XCTAssertTrue(metrics(app).contains("caretVisible=1"))
    }

    /// A long paste scrolls the same way: caret at the end in view, and a drag
    /// brings back the first line.
    func testPastedLongTextScrollsInsideTheComposer() {
        // Under the 200 characters that would make it a chip.
        let text = (1...20).map { "Line \($0)" }.joined(separator: "\n")
        UIPasteboard.general.string = text
        let app = XCUIApplication()
        app.launch()
        let box = composer(app)
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        box.tap()
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "the edit menu offers Paste")
        paste.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        if allow.waitForExistence(timeout: 2) { allow.tap() }
        let pasted = NSPredicate(format: "value == %@", text)
        wait(for: [expectation(for: pasted, evaluatedWith: box)], timeout: 10)
        let after = metrics(app)
        for flag in ["scrolls=1", "atMax=1", "caretVisible=1", "top=0"] {
            XCTAssertTrue(after.contains(flag), "\(flag) missing from \(after)")
        }
        dragDown(in: box, times: 4)
        XCTAssertTrue(metrics(app).contains("top=1"), "a drag inside the box shows the first pasted line")
    }

    // MARK: Pasted chips and the full-screen editor

    /// Pastes into the empty box through the edit menu.
    private func pasteIntoBox(_ text: String, _ app: XCUIApplication) {
        UIPasteboard.general.string = text
        let box = composer(app)
        box.tap()
        box.press(forDuration: 1.0)
        let paste = app.menuItems["Paste"].exists ? app.menuItems["Paste"] : app.buttons["Paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 5), "the edit menu offers Paste")
        paste.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        if allow.waitForExistence(timeout: 2) { allow.tap() }
    }

    private func shoot(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["URIEL_SHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
    }

    /// The old box looped in layout on a paste like this and the app hung. A
    /// long paste with no line breaks, then as text in the box, typing,
    /// rotating and putting the keyboard away: the app answers throughout.
    func testALongPasteIsAChipAndTheAppStaysResponsiveAsText() {
        let text = String(repeating: "word and ", count: 600)
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(composer(app).waitForExistence(timeout: 10))
        pasteIntoBox(text, app)
        let chip = app.buttons["composer.paste.chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "a long paste becomes a chip")
        XCTAssertFalse((composer(app).value as? String ?? "").contains("word and"), "and stays out of the box")
        shoot(app, "chip")

        chip.tap()
        XCTAssertTrue(app.buttons["composer.paste.insert"].waitForExistence(timeout: 5))
        shoot(app, "chip-open")
        app.buttons["composer.paste.insert"].tap()
        XCTAssertTrue(chip.waitForNonExistence(timeout: 5))
        let box = composer(app)
        let filled = NSPredicate(format: "value CONTAINS 'word and word and'")
        wait(for: [expectation(for: filled, evaluatedWith: box)], timeout: 10)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Insert as Text gives the box the keyboard")
        XCTAssertTrue(metrics(app).contains("atMax=1"))
        box.typeText("typed after")
        XCTAssertTrue((box.value as? String ?? "").contains("typed after"))
        XCUIDevice.shared.orientation = .landscapeLeft
        box.typeText(" sideways")
        XCUIDevice.shared.orientation = .portrait
        let start = Date()
        let after = metrics(app)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10, "the app answers after rotating")
        XCTAssertTrue(after.contains("scrolls=1"), after)
        XCTAssertTrue((box.value as? String ?? "").contains("sideways"))
        shoot(app, "long-text-in-box")
    }

    func testARemovedChipComesBackWithUndo() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(composer(app).waitForExistence(timeout: 10))
        pasteIntoBox(String(repeating: "keep me ", count: 60), app)
        let chip = app.buttons["composer.paste.chip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        app.buttons["composer.paste.remove"].tap()
        XCTAssertTrue(chip.waitForNonExistence(timeout: 5))
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3), "removing a chip offers Undo")
        shoot(app, "chip-removed-undo")
        undo.tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
    }

    /// A chip and typed words survive the app being killed.
    func testDraftAndChipSurviveRelaunch() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(composer(app).waitForExistence(timeout: 10))
        pasteIntoBox(String(repeating: "survive ", count: 60), app)
        XCTAssertTrue(app.buttons["composer.paste.chip"].waitForExistence(timeout: 5))
        composer(app).typeText("and these words")
        Thread.sleep(forTimeInterval: 1) // the draft saves 0.4 s after the last change
        app.terminate()
        app.launchArguments += ["-UrielKeepDrafts", "YES"]
        app.launch()
        XCTAssertTrue(composer(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["composer.paste.chip"].waitForExistence(timeout: 5), "the chip is back")
        XCTAssertEqual(composer(app).value as? String, "and these words")
    }

    func testExpandOpensTheFullScreenEditorAndDoneKeepsTheText() {
        let app = XCUIApplication()
        app.launch()
        let box = composer(app)
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        box.tap()
        box.typeText("One\nTwo")
        XCTAssertFalse(app.buttons["composer.expand"].exists, "not for a short draft")
        box.typeText("\nThree\nFour\nFive")
        let expand = app.buttons["composer.expand"]
        XCTAssertTrue(expand.waitForExistence(timeout: 5))
        shoot(app, "expand-button")
        expand.tap()
        let editor = app.descendants(matching: .any).matching(identifier: "composer.editor.draft").firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText(" plus")
        shoot(app, "full-screen-editor")
        app.buttons["composer.editor.done"].tap()
        XCTAssertTrue(box.waitForExistence(timeout: 5))
        let value = box.value as? String ?? ""
        XCTAssertTrue(value.contains("One\nTwo") && value.contains("plus"), value)
    }
}

extension XCUIElement {
    /// True once the element can take a tap (nothing covering it, not animating off).
    func waitForHittable(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists, isHittable { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return exists && isHittable
    }
}
