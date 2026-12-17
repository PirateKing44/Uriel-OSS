import XCTest

@MainActor
final class NavigationUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Opens a Team row from the iPhone chat list.
    private func openTeam(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 10) {
        let row = app.buttons["chats.team.\(id)"]
        // Wait for the V3 header before reading its restored expansion.
        // A row can be absent while the initial list is still loading.
        let header = app.buttons["chats.group.teams"]
        XCTAssertTrue(header.waitForExistence(timeout: timeout), "Teams disclosure missing")
        if header.value as? String == "Collapsed" {
            header.tap()
            XCTAssertEqual(header.value as? String, "Expanded")
        }
        XCTAssertTrue(row.waitForExistence(timeout: timeout), "Team row \(id) missing from the chat list")
        row.tap()
        XCTAssertTrue(app.buttons["Fixture \(id) agent"].waitForExistence(timeout: 10), "Team \(id) board did not open")
    }

    /// A tab in the app's tab bar.
    private func tab(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        let identifier = switch name {
        case "Projects": "tab.projects"
        case "Activity": "tab.activity"
        case "Grok Bots": "tab.grokBots"
        case "Hermes": "tab.hermes"
        default: ""
        }
        let rail = identifier.isEmpty ? app.buttons["__missing_tab__"] : app.buttons[identifier]
        return identifier.isEmpty ? app.tabBars.buttons[name] : rail
    }

    /// Selects a tab in the app's tab bar.
    private func selectTab(_ app: XCUIApplication, _ name: String, timeout: TimeInterval = 10) {
        let button = tab(app, name)
        XCTAssertTrue(button.waitForExistence(timeout: timeout), "\(name) tab missing from the tab bar")
        button.tap()
    }

    /// Any element whose label contains `text` (transcript text is split across views).
    private func text(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Pops one screen with the navigation bar back button.
    private func goBack(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
    }

    func testOpenSubteamFromBoardThenBackToList() {
        let app = XCUIApplication()
        app.launch()
        openTeam(app, "parent", timeout: 15)
        app.buttons["Board"].tap()
        let child = app.buttons["team.subteam.child"]
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        child.tap()
        XCTAssertTrue(app.buttons["Fixture child agent"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
        goBack(app)
        XCTAssertTrue(app.buttons["Fixture parent agent"].waitForExistence(timeout: 5))
        goBack(app)
        XCTAssertTrue(app.buttons["chats.team.parent"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testRepeatedTeamSwitchingFromList() {
        let app = XCUIApplication()
        app.launch()
        for (index, id) in ["parent", "child", "parent", "child"].enumerated() {
            openTeam(app, id, timeout: index == 0 ? 15 : 10)
            goBack(app)
        }
        XCTAssertTrue(app.buttons["chats.team.parent"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testSwitchToSubteamAfterBrowsingWorkspaceFolder() {
        let app = XCUIApplication()
        app.launch()
        openTeam(app, "parent", timeout: 15)
        let workspace = app.buttons["Workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 5))
        workspace.tap()
        let folder = app.buttons["Test folder"]
        XCTAssertTrue(folder.waitForExistence(timeout: 5))
        folder.tap()
        let folderTitle = app.staticTexts["files.currentFolder"]
        XCTAssertTrue(folderTitle.waitForExistence(timeout: 5))
        XCTAssertEqual(folderTitle.label, "Test folder")
        app.buttons["files.back"].tap()
        XCTAssertEqual(folderTitle.label, "Project files")
        folder.tap()
        XCTAssertEqual(folderTitle.label, "Test folder")
        app.buttons["Close explorer"].tap()
        XCTAssertTrue(app.buttons["Fixture parent agent"].waitForExistence(timeout: 5), "Closing the explorer must keep the current team open")
        app.buttons["Board"].tap()
        let child = app.buttons["team.subteam.child"]
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        child.tap()
        XCTAssertTrue(app.buttons["Fixture child agent"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: Tabs (Step 6)

    func testRootHasProjectsGrokBotsAndHermesTabs() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(tab(app, "Projects").waitForExistence(timeout: 15))
        XCTAssertTrue(tab(app, "Grok Bots").exists)
        XCTAssertTrue(tab(app, "Hermes").waitForExistence(timeout: 10), "Hermes is on in the fixture host")
        // The Chats list no longer has Grok Bots or Hermes rows: they are tabs.
        XCTAssertFalse(app.buttons["chats.grokBots"].exists)
        XCTAssertFalse(app.buttons["chats.hermes"].exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testPushInEachTabSurvivesSwitchingTabs() {
        let app = XCUIApplication()
        app.launch()
        // Projects: push a Team.
        openTeam(app, "parent", timeout: 15)

        // Grok Bots: the roster is the tab's root; a bot pushes on it.
        selectTab(app, "Grok Bots")
        let sage = app.buttons["grokBots.bot.sage"]
        XCTAssertTrue(sage.waitForExistence(timeout: 10), "Grok Bots roster did not load in its tab")
        XCTAssertFalse(app.buttons["Fixture parent agent"].exists, "The Projects push must not show in Grok Bots")
        sage.tap()
        XCTAssertTrue(text(app, "Fixture reply from sage").waitForExistence(timeout: 10), "Bot thread did not open in the Grok Bots tab")

        // Back to Projects: the Team is still pushed.
        selectTab(app, "Projects")
        XCTAssertTrue(app.buttons["Fixture parent agent"].waitForExistence(timeout: 5), "The Projects push was lost on a tab switch")
        XCTAssertFalse(text(app, "Fixture reply from sage").exists)

        // Back to Grok Bots: the bot is still pushed, and back goes to its roster.
        selectTab(app, "Grok Bots")
        XCTAssertTrue(text(app, "Fixture reply from sage").waitForExistence(timeout: 5), "The Grok Bots push was lost on a tab switch")
        goBack(app)
        XCTAssertTrue(app.buttons["grokBots.bot.sage"].waitForExistence(timeout: 5), "Back from a bot must land on the roster")

        // Projects is still on its Team, and backs out to the list.
        selectTab(app, "Projects")
        XCTAssertTrue(app.buttons["Fixture parent agent"].waitForExistence(timeout: 5))
        goBack(app)
        XCTAssertTrue(app.buttons["chats.team.parent"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testHermesTabKeepsItsChromeAndOpenThreadAcrossTabSwitches() {
        let app = XCUIApplication()
        app.launch()
        selectTab(app, "Hermes", timeout: 20)
        // The DeepSeek Harness chrome: threads button, agent switcher, new thread.
        let picker = app.buttons["hermes.agentPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "Hermes header missing in its tab")
        XCTAssertTrue(app.buttons["hermes.sidebar"].exists)
        XCTAssertTrue(app.buttons["hermes.newThread"].exists)
        // V3 opens on the overview. Enter the fixture thread before
        // checking its last reply. The first turn can be offscreen.
        let bookings = text(app, "Why bookings dropped last week")
        XCTAssertTrue(bookings.waitForExistence(timeout: 10), "Bookings thread missing from the Hermes overview")
        bookings.tap()
        XCTAssertTrue(text(app, "Want me to deploy it?").waitForExistence(timeout: 10), "Hermes home thread did not load")

        // Open another thread from the drawer.
        app.buttons["hermes.sidebar"].tap()
        let creative = app.buttons["hermes.thread.creative"]
        XCTAssertTrue(creative.waitForExistence(timeout: 5), "Hermes drawer did not open")
        XCTAssertFalse(app.buttons["hermes.drawer.chats"].exists, "The tab bar replaces the drawer's Uriel Chats row")
        creative.tap()
        XCTAssertTrue(text(app, "Switched the retargeting ad set to Creative A").waitForExistence(timeout: 10), "Thread from the drawer did not open")

        // Away and back: the same thread, Projects untouched.
        selectTab(app, "Projects")
        XCTAssertTrue(app.buttons["chats.newChat"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["hermes.agentPicker"].exists)
        selectTab(app, "Hermes")
        XCTAssertTrue(text(app, "Switched the retargeting ad set to Creative A").waitForExistence(timeout: 10), "Hermes lost its open thread on a tab switch")
        XCTAssertTrue(app.buttons["hermes.agentPicker"].exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testHermesTabIsAbsentWhenHermesIsOff() {
        let app = XCUIApplication()
        app.launchArguments += ["-NavHermesMode", "off"]
        app.launch()
        XCTAssertTrue(tab(app, "Grok Bots").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["chats.newChat"].waitForExistence(timeout: 10))
        // Give the first status call time to land; the tab must not appear.
        XCTAssertFalse(tab(app, "Hermes").waitForExistence(timeout: 4), "Hermes tab shown while Hermes is off")
        XCTAssertTrue(tab(app, "Projects").exists)
        XCTAssertTrue(tab(app, "Grok Bots").exists)
        XCTAssertFalse(tab(app, "Hermes").exists)
    }

    func testHermesTurningOffWhileSelectedFallsBackToProjects() {
        let app = XCUIApplication()
        app.launchArguments += ["-NavHermesOffAfter", "8"]
        app.launch()
        selectTab(app, "Hermes", timeout: 20)
        XCTAssertTrue(app.buttons["hermes.agentPicker"].waitForExistence(timeout: 10))
        // The host turns Hermes off; the status poll (5 s while the socket is down) sees it.
        XCTAssertTrue(tab(app, "Hermes").waitForNonExistence(timeout: 25), "Hermes tab stayed after Hermes went off")
        XCTAssertTrue(app.buttons["chats.newChat"].waitForExistence(timeout: 5), "Projects did not show after Hermes went off")
        XCTAssertTrue(tab(app, "Projects").isSelected)
        XCTAssertFalse(app.buttons["hermes.agentPicker"].exists)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: First message recovery

    /// The new-chat host fixture records a pending receipt on the first POST
    /// and only returns its chat on a same-key replay. This verifies the phone
    /// holds the original draft, uses the recovery affordance when needed,
    /// opens that one chat, and sends the first prompt exactly once.
    func testNewChatRecoversAPendingCreateAndSendsTheOriginalPrompt() {
        let app = XCUIApplication()
        app.launch()
        let newChat = app.buttons["chats.newChat"]
        XCTAssertTrue(newChat.waitForExistence(timeout: 15))
        newChat.tap()

        let draft = app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10), "New Chat composer missing")
        draft.tap()
        let onboarding = app.buttons["Continue"]
        if onboarding.exists && onboarding.isHittable { onboarding.tap() }
        draft.typeText("Recover this exact first prompt")
        capture("New Chat")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()

        capture("Preparing")
        XCTAssertTrue(app.buttons["conversation.title"].waitForExistence(timeout: 15), "Automatic recovery must not require a second tap")

        let firstPrompt = text(app, "Recover this exact first prompt")
        XCTAssertTrue(firstPrompt.waitForExistence(timeout: 12), "The recovered chat did not retain the original prompt")
        XCTAssertTrue(app.buttons["conversation.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(text(app, "FIXTURE DUPLICATE FIRST MESSAGE").exists, "Recovery posted the original prompt more than once")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// A cold project transcript must settle on its last line after delayed
    /// rows are laid out. The existing flick test below covers momentum. This
    /// one makes opening itself part of the assertion, which caught the iPhone
    /// mid-transcript landing reported in build 37.
    func testSteeringAQueuedFollowUpClearsTheQueueWhileWorking() {
        let app = XCUIApplication()
        app.launchArguments += ["-FixtureProjectTranscript", "busy", "-uriel.composer.busyEnter", "queue"]
        app.launch()
        let working = text(app, "Working")
        XCTAssertTrue(working.waitForExistence(timeout: 12))
        let draft = app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
        let send = app.buttons["composer.send"]
        let queue = text(app, "Queued, sends")
        let followUp = "Check the calendar"
        draft.tap()
        draft.typeText(followUp)
        send.tap()
        XCTAssertTrue(queue.waitForExistence(timeout: 4))
        XCTAssertLessThanOrEqual(working.frame.maxY, queue.frame.minY)
        capture("Queued follow-up")
        draft.tap()
        draft.typeText(followUp)
        send.press(forDuration: 0.8)
        app.buttons["Steer now"].tap()
        XCTAssertTrue(queue.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["composer.stop"].waitForExistence(timeout: 4))
        let sent = text(app, followUp)
        XCTAssertTrue(sent.waitForExistence(timeout: 4))
        XCTAssertLessThanOrEqual(sent.frame.maxY, working.frame.minY)
        XCTAssertLessThanOrEqual(working.frame.maxY, draft.frame.minY)
        XCTAssertLessThan(draft.frame.minY - working.frame.maxY, 50)
        capture("Steered follow-up")
    }

    func testLongProjectTranscriptOpensWithLatestReplyAboveComposer() {
        let app = XCUIApplication()
        app.launchArguments += ["-FixtureProjectTranscript", "delayed"]
        app.launch()
        // The fixture routes to the selected project on launch. Exercise
        // the cold navigation path before the delayed page arrives.
        let last = text(app, "Project transcript final reply")
        XCTAssertTrue(last.waitForExistence(timeout: 12), "Long project transcript did not finish loading")
        let composer = app.descendants(matching: .any).matching(identifier: "composer.draft").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let jump = app.buttons["conversation.scrollToBottom"]
        XCTAssertTrue(jump.waitForNonExistence(timeout: 3), "A cold open should land at the end without requiring a jump")
        capture("Long project chat")
        XCTAssertGreaterThan(last.frame.minY, app.windows.firstMatch.frame.minY)
        XCTAssertLessThanOrEqual(last.frame.maxY, composer.frame.minY, "Latest project reply is obscured by the composer")
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.67))
        QuiescenceSkip.during {
            start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(jump.waitForExistence(timeout: 3))
            jump.tap()
        }
        XCTAssertTrue(jump.waitForNonExistence(timeout: 4))
        XCTAssertTrue(last.waitForExistence(timeout: 4))
        XCTAssertLessThanOrEqual(last.frame.maxY, composer.frame.minY)
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: Jump to latest (build 31: lost taps while the transcript moved)

    /// A hard flick up, then a tap on the jump button straight away, while the
    /// transcript is still decelerating. Every tap must stop the scroll, land
    /// on the last row (fully above the composer) and hide the button.
    func testJumpToLatestWorksOnEveryTapWhileTheTranscriptStillMoves() {
        let app = XCUIApplication()
        app.launch()
        selectTab(app, "Grok Bots", timeout: 15)
        let bot = app.buttons["grokBots.bot.longbot"]
        XCTAssertTrue(bot.waitForExistence(timeout: 10), "Long fixture thread missing from the roster")
        bot.tap()
        let last = text(app, "Long thread final reply")
        XCTAssertTrue(last.waitForExistence(timeout: 10), "The thread opens at its end")
        let composer = app.descendants(matching: .any).matching(identifier: "grokbot.composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let jump = app.buttons["grokbot.scrollToBottom"]
        XCTAssertFalse(jump.exists, "No jump button at the end")

        let window = app.windows.firstMatch
        var tapsWhileMoving = 0
        for round in 1...4 {
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            // XCUITest normally waits for the app to settle before each event,
            // which would let the momentum finish first.
            QuiescenceSkip.during {
                start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
                XCTAssertTrue(jump.waitForExistence(timeout: 2), "Round \(round): the jump button shows once scrolled away")
                let before = XCUIScreen.main.screenshot().pngRepresentation
                let after = XCUIScreen.main.screenshot().pngRepresentation
                if before != after { tapsWhileMoving += 1 }
                jump.tap()
            }
            XCTAssertTrue(jump.waitForNonExistence(timeout: 3), "Round \(round): one tap re-pins and hides the button")
            XCTAssertTrue(last.waitForExistence(timeout: 3), "Round \(round): the last row is on screen")
            // Fully visible: inside the window and above the composer.
            let lastFrame = last.frame
            XCTAssertGreaterThan(lastFrame.minY, window.frame.minY, "Round \(round): the last row's top is on screen")
            XCTAssertLessThanOrEqual(lastFrame.maxY, composer.frame.minY, "Round \(round): the last row ends above the composer")
            // Still at the end a moment later (nothing pulled it back up).
            Thread.sleep(forTimeInterval: 0.6)
            XCTAssertFalse(jump.exists, "Round \(round): the pin held")
            XCTAssertLessThanOrEqual(last.frame.maxY, composer.frame.minY)
        }
        XCTAssertGreaterThan(tapsWhileMoving, 0, "No tap landed while the transcript was still moving; the test did not exercise momentum")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Send pressed while the transcript is still decelerating from a flick
    /// goes through the same scroll to the end as "jump to latest": every
    /// time, the momentum stops at the tap, the last row ends above the
    /// composer before the (slow) send returns, and the list follows again.
    func testSendDuringAFlickLandsAtTheEnd() {
        let app = XCUIApplication()
        app.launch()
        selectTab(app, "Grok Bots", timeout: 15)
        let bot = app.buttons["grokBots.bot.longbot"]
        XCTAssertTrue(bot.waitForExistence(timeout: 10), "Long fixture thread missing from the roster")
        bot.tap()
        let last = text(app, "Long thread final reply")
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        let composer = app.descendants(matching: .any).matching(identifier: "grokbot.composer").firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        let send = app.buttons["grokbot.send"]
        let jump = app.buttons["grokbot.scrollToBottom"]

        let window = app.windows.firstMatch
        var sendsWhileMoving = 0
        for round in 1...3 {
            composer.tap()
            composer.typeText("Round \(round)")
            XCTAssertTrue(send.waitForExistence(timeout: 3))
            let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
            let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
            QuiescenceSkip.during {
                start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
                XCTAssertTrue(jump.waitForExistence(timeout: 2), "Round \(round): scrolled away from the end")
                let before = XCUIScreen.main.screenshot().pngRepresentation
                let after = XCUIScreen.main.screenshot().pngRepresentation
                if before != after { sendsWhileMoving += 1 }
                send.tap()
                // At the end straight away, while the send is still on its way
                // (the fixture takes 1.5 s), not only once it comes back.
                let deadline = Date().addingTimeInterval(1.2)
                var landed = false
                while Date() < deadline, !landed {
                    landed = last.exists && last.frame.maxY <= composer.frame.minY && !jump.exists
                }
                XCTAssertTrue(landed, "Round \(round): Send scrolls to the end at the tap, before the send returns")
            }
            XCTAssertTrue(jump.waitForNonExistence(timeout: 3), "Round \(round): Send re-pins and hides the jump button")
            XCTAssertTrue(last.waitForExistence(timeout: 3), "Round \(round): the last row is on screen")
            XCTAssertLessThanOrEqual(last.frame.maxY, composer.frame.minY, "Round \(round): the last row ends above the composer")
            // The message went: the box is empty again.
            let cleared = NSPredicate(format: "value == nil OR value == '' OR NOT (value CONTAINS 'Round')")
            wait(for: [expectation(for: cleared, evaluatedWith: composer)], timeout: 5)
            Thread.sleep(forTimeInterval: 0.6)
            XCTAssertFalse(jump.exists, "Round \(round): the pin held")
            XCTAssertLessThanOrEqual(last.frame.maxY, composer.frame.minY)
        }
        XCTAssertGreaterThan(sendsWhileMoving, 0, "No Send landed while the transcript was still moving; the test did not exercise momentum")
        XCTAssertEqual(app.state, .runningForeground)
    }
}

/// Lets a few XCUITest events go without waiting for the app to go idle, so a
/// tap can land while a scroll is still decelerating. Swaps
/// `XCUIApplicationProcess`'s pre/post-event quiescence checks for the block.
@MainActor
enum QuiescenceSkip {
    static func during(_ body: () -> Void) {
        guard let process = NSClassFromString("XCUIApplicationProcess") else {
            body()
            return
        }
        let selectors = ["shouldSkipPreEventQuiescence", "shouldSkipPostEventQuiescence"].map(NSSelectorFromString)
        var restore: [(Method, IMP)] = []
        let skip: @convention(block) (AnyObject) -> Bool = { _ in true }
        for selector in selectors {
            guard let method = class_getInstanceMethod(process, selector) else { continue }
            restore.append((method, method_setImplementation(method, imp_implementationWithBlock(skip))))
        }
        defer { for (method, imp) in restore { method_setImplementation(method, imp) } }
        body()
    }
}
