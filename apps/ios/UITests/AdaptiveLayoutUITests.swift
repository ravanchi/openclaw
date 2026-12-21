import UIKit
import XCTest

@MainActor
final class AdaptiveLayoutUITests: XCTestCase {
    func testChatToolbarFitsCurrentWindow() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-initial-destination", "chat",
            "--openclaw-screenshot-mode",
            "--openclaw-ui-test-readiness",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let input = app.descendants(matching: .any)["chat-message-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 30))
        let identity = app.descendants(matching: .any)["chat-agent-identity"].firstMatch
        let actions = app.buttons["Chat actions"].firstMatch
        XCTAssertTrue(identity.waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(identity.frame))
        let showSidebar = app.buttons["RootTabs.Sidebar.Show"].firstMatch
        let phone = UIDevice.current.userInterfaceIdiom == .phone
        let controls = [showSidebar, actions]
        for control in controls {
            XCTAssertTrue(control.waitForExistence(timeout: 5))
            let geometry = XCTAttachment(string: "window=\(app.windows.firstMatch.frame) control=\(control.frame)")
            geometry.lifetime = .keepAlways
            add(geometry)
            XCTAssertTrue(control.isHittable)
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(control.frame))
        }
        self.capture("chat-toolbar-current-window", in: app)
        try self.assertToolbarPainted(controls, in: app.windows.firstMatch)
        actions.tap()
        let pin = app.buttons["Pin"].firstMatch
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertTrue(pin.isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(pin.frame))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        if phone {
            self.phoneTabs(in: app)["More"].tap()
        } else {
            showSidebar.tap()
        }
        let gatewaySettings = app.buttons["RootTabs.Sidebar.GatewaySettings"].firstMatch
        XCTAssertTrue(gatewaySettings.waitForExistence(timeout: 5))
        XCTAssertTrue(gatewaySettings.isHittable)
        gatewaySettings.tap()
        let readiness = app.descendants(matching: .any)["RootTabs.Ready"].firstMatch
        self.expectation(for: NSPredicate(format: "value == %@", "ready:gateway"), evaluatedWith: readiness)
        self.waitForExpectations(timeout: 10)
    }

    /// AX hit testing remains true when an ancestor mask clips native bar pixels.
    /// Use the light fixture to distinguish painted glyphs from the empty side strip.
    private func assertToolbarPainted(_ controls: [XCUIElement], in window: XCUIElement) throws {
        let bounds = CGRect(origin: .zero, size: window.frame.size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let screenshot = window.screenshot().image
        let rendered = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            screenshot.draw(in: bounds)
        }
        let image = try XCTUnwrap(rendered.cgImage)
        XCTAssertEqual(image.bitsPerPixel, 32)
        let data = try XCTUnwrap(image.dataProvider?.data)
        let pixels = try XCTUnwrap(CFDataGetBytePtr(data))
        for control in controls {
            let frame = control.frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
                .intersection(bounds).integral
            var paintedPixels = 0
            for y in Int(frame.minY)..<Int(frame.maxY) {
                for x in Int(frame.minX)..<Int(frame.maxX) {
                    let offset = y * image.bytesPerRow + x * 4
                    if min(pixels[offset], pixels[offset + 1], pixels[offset + 2]) < 180 {
                        paintedPixels += 1
                    }
                }
            }
            XCTAssertGreaterThan(
                paintedPixels,
                20,
                "Toolbar control is tappable but visually clipped: \(control.label)")
        }
    }

    func testOfflineChatAdaptsAcrossRotationAndRemembersHiddenSidebar() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
            "--openclaw-ui-test-readiness",
            "-onboarding.completed", "YES",
            "-gateway.preferredStableID", "adaptive-offline",
            "-onboarding.quickSetupDismissed", "YES",
        ]
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        try self.requireExpandedWindow(in: app)
        self.rotateWindow(in: app, portrait: true)
        let show = app.buttons.matching(identifier: "RootTabs.Sidebar.Show").firstMatch
        let hide = app.buttons.matching(identifier: "RootTabs.Sidebar.Hide").firstMatch
        let usesCompactPortrait = app.windows.firstMatch.frame.width < 800
        XCTAssertTrue((usesCompactPortrait ? show : hide).waitForExistence(timeout: 30))
        self.capture(
            usesCompactPortrait ? "expanded-portrait-drawer-closed" : "expanded-portrait-persistent-sidebar",
            in: app)

        self.rotateWindow(in: app, portrait: false)
        XCTAssertTrue(hide.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(app.windows.firstMatch.frame.width, 800)
        self.capture("expanded-landscape-persistent-sidebar", in: app)
        hide.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        self.capture("expanded-landscape-bounded-chat", in: app)

        self.rotateWindow(in: app, portrait: true)
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        self.rotateWindow(in: app, portrait: false)
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        XCTAssertFalse(hide.exists)
        self.capture("expanded-landscape-hidden-preference-restored", in: app)
    }

    func testPhoneOfflineChatKeepsCompactLayout() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone compact layout")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "-sidebar.pinnedPages", "sessions",
            "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
            "--openclaw-ui-test-readiness",
            "-onboarding.completed", "YES",
            "-gateway.preferredStableID", "adaptive-offline",
            "-onboarding.quickSetupDismissed", "YES",
        ]
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        try XCTSkipUnless(
            min(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height) < 500,
            "Requires compact phone space")
        let home = self.phoneTabs(in: app)["Home"]
        let composer = app.otherElements["chat-composer-surface"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        let transcript = app.descendants(matching: .any)["chat-transcript"].firstMatch
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.frame.minX, transcript.frame.minX + 8, accuracy: 1)
        XCTAssertEqual(composer.frame.maxX, transcript.frame.maxX - 8, accuracy: 1)
        self.capture("iphone-portrait-compact-chat", in: app)
        self.rotateWindow(in: app, portrait: false, minimumWidth: 0)
        XCTAssertTrue(home.exists)
        self.capture("iphone-landscape-compact-chat", in: app)
        self.rotateWindow(in: app, portrait: true)
        home.tap()
        let search = app.buttons["Home.Search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(search.isHittable)
        let create = app.buttons["Home.CreateMenu"]
        XCTAssertTrue(create.exists)
        self.capture("home-header", in: app)
        XCTAssertEqual(search.frame.maxX, create.frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(search.frame.width, 44)
        XCTAssertGreaterThanOrEqual(create.frame.width, 44)
        create.tap()
        let menu = app.collectionViews.buttons
        XCTAssertTrue(menu["New Chat"].waitForExistence(timeout: 5))
        XCTAssertFalse(menu["New Chat"].isEnabled)
        XCTAssertFalse(menu["New Automation"].isEnabled)
        home.tap()
        search.tap()
        XCTAssertTrue(app.textFields["Search.Field"].waitForExistence(timeout: 5))
        app.buttons["Search.Close"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        self.phoneTabs(in: app).element(boundBy: 1).tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
    }

    func testHomeShowsScheduledAutomationsAcrossAgents() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-info-populated", "--openclaw-automations-long-list",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let home = self.phoneTabs(in: app)["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        home.tap()
        let brief = app.buttons["Home.Automation.brief"]
        let sweep = app.buttons["Home.Automation.sweep"]
        XCTAssertTrue(brief.waitForExistence(timeout: 5))
        let run = app.buttons["Home.Activity.event-7"]
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        app.swipeUp()
        self.capture("home-schedules", in: app)
        XCTAssertLessThan(run.frame.minY, brief.frame.minY)
        XCTAssertTrue(brief.label.contains("Research"))
        XCTAssertTrue(brief.label.contains("8:30"))
        XCTAssertTrue(sweep.label.contains("Molty"))
        XCTAssertTrue(sweep.label.contains("9:00"))
        XCTAssertLessThan(brief.frame.minY, sweep.frame.minY)
        XCTAssertFalse(app.buttons["Home.Automation.release"].exists)
        let fourth = app.buttons["Home.Automation.long-1"]
        XCTAssertFalse(fourth.exists)
        let more = app.buttons["Home.UpcomingMore"]
        XCTAssertTrue(more.isHittable)
        more.tap()
        XCTAssertTrue(fourth.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Home.Automation.long-3"].exists)
        XCTAssertFalse(app.buttons["Home.Automation.long-4"].exists)
        XCTAssertTrue(more.exists)
        app.swipeUp()
        self.capture("home-expanded", in: app)
        brief.tap()
        XCTAssertTrue(app.buttons["Run now"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Research"].exists)
    }

    func testHomeOpensFinishedAutomationFromActivity() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-info-populated", "--openclaw-automations-long-list",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let home = self.phoneTabs(in: app)["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        home.tap()
        let run = app.buttons["Home.Activity.event-7"]
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        if !run.isHittable { app.swipeUp() }
        XCTAssertTrue(run.label.contains("Research"))
        XCTAssertTrue(run.label.contains("Completed"))
        self.capture("home-automation-run", in: app)
        run.tap()
        XCTAssertTrue(app.buttons["Run now"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Research"].exists)
    }

    func testHomeOpensQuestionInChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-empty-chat-fixture",
            "--openclaw-protected-question-fixture", "--openclaw-appearance", "dark",
        ]
        app.launch()
        defer { app.terminate() }
        let home = self.phoneTabs(in: app)["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        home.tap()
        let question = app.buttons["Home.Question"]
        XCTAssertTrue(question.waitForExistence(timeout: 8))
        self.capture("home-question", in: app)
        question.tap()
        XCTAssertTrue(app.secureTextFields["Secret value"].waitForExistence(timeout: 8))
    }

    func testHomeShowsPendingAndWorkingSessions() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let home = self.phoneTabs(in: app)["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        home.tap()
        let approval = app.buttons["Home.Approval"].firstMatch
        XCTAssertTrue(approval.waitForExistence(timeout: 5))
        let working = app.buttons["Home.Working.agent:main:rows-mapping"]
        XCTAssertTrue(working.waitForExistence(timeout: 5))
        let live = app.buttons["Home.Working.agent:research:main"]
        XCTAssertTrue(live.waitForExistence(timeout: 5))
        XCTAssertTrue(live.label.contains("Checking the release calendar for conflicts."))
        XCTAssertTrue(live.label.contains("Compare launch dates"))
        XCTAssertTrue(live.label.contains("Research"))
        XCTAssertFalse(app.staticTexts["My agents"].exists)
        XCTAssertFalse(app.buttons["Home.Agent.main"].exists)
        XCTAssertTrue(home.isSelected)
        self.capture("home-activity", in: app)
        app.swipeUp()
        let notes = app.buttons["Home.Activity.event-6"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Home.AllSessions"].exists)
        XCTAssertTrue(notes.label.contains("Research"))
        XCTAssertTrue(notes.label.contains("Completed"))
        XCTAssertTrue(notes.label.contains("Compared five interviews"))
        let timedOut = app.buttons["Home.Activity.event-5"]
        XCTAssertTrue(timedOut.label.contains("Timed out"))
        XCTAssertFalse(timedOut.label.contains("An earlier map"))
        XCTAssertLessThan(notes.frame.minY, timedOut.frame.minY)
        let earlier = app.buttons["Home.Activity.event-4"]
        XCTAssertTrue(earlier.label.contains("Interview notes"))
        XCTAssertTrue(earlier.label.contains("Cancelled"))
        XCTAssertFalse(earlier.label.contains("Compared five interviews"))
        XCTAssertLessThan(timedOut.frame.minY, earlier.frame.minY)
        self.capture("home-feed", in: app)
        let more = app.buttons["Home.ActivityMore"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let older = app.buttons["Home.Activity.event-1"]
        XCTAssertTrue(older.waitForExistence(timeout: 5))
        XCTAssertTrue(older.label.contains("Interview notes"))
        XCTAssertFalse(older.label.contains("Compared five interviews"))
        XCTAssertFalse(more.exists)
        XCTAssertTrue(notes.exists)
        self.phoneTabs(in: app)["More"].tap()
        app.buttons["RootTabs.Sidebar.Show"].firstMatch.tap()
        let drawer = app.buttons["RootTabs.Sidebar.StatusScope"]
        XCTAssertTrue(drawer.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Compare launch dates"))
            .firstMatch.label.contains("Research"))
        self.capture("home-all-agents", in: app)
        app.buttons["RootTabs.Sidebar.Hide"].tap()
        self.phoneTabs(in: app)["Home"].tap()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        app.swipeDown()
        approval.tap()
        XCTAssertTrue(self.phoneTabs(in: app).element(boundBy: 1).isSelected)
    }

    func testHomeKeepsOtherAgentsWhileInactive() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture", "--openclaw-ui-test-readiness",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let home = self.phoneTabs(in: app)["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        home.tap()
        let notes = app.buttons["Home.Activity.event-6"]
        app.swipeUp()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        self.capture("home-active", in: app)
        let phase = app.descendants(matching: .any)["RootTabs.Ready"].firstMatch
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.75))
        top.press(forDuration: 0.05, thenDragTo: bottom)
        XCTAssertEqual(phase.value as? String, "inactive:sessions")
        let keptActivity = notes.exists
        let keptWorking = app.buttons["Home.Working.agent:research:main"].exists
        bottom.press(forDuration: 0.05, thenDragTo: top)
        XCTAssertEqual(phase.value as? String, "ready:sessions")
        XCTAssertTrue(notes.exists)
        self.capture("home-resumed", in: app)
        XCTAssertTrue(keptActivity)
        XCTAssertTrue(keptWorking)
    }

    func testHomeKeepsBothAgentsAfterOpeningActivity() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        XCTAssertTrue(tabs["Molty"].waitForExistence(timeout: 30))
        tabs["Home"].tap()
        XCTAssertTrue(app.buttons["Home.Working.agent:research:main"].waitForExistence(timeout: 5))
        app.swipeUp()
        let notes = app.buttons["Home.Activity.event-6"]
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        notes.tap()
        XCTAssertTrue(tabs["Research"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Research"].isSelected)
        tabs["Home"].tap()
        XCTAssertTrue(app.buttons["Home.Working.agent:main:rows-mapping"].waitForExistence(timeout: 5))
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        app.swipeDown()
        app.buttons["Home.Working.agent:main:rows-mapping"].tap()
        XCTAssertTrue(tabs["Molty"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Molty"].isSelected)
        XCTAssertEqual(app.staticTexts["chat-header-title"].label, "iOS mapping, tempbook")
    }

    func testHomeCreationMenu() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        XCTAssertTrue(tabs["Home"].waitForExistence(timeout: 30))
        tabs["Home"].tap()
        let create = app.buttons["Home.CreateMenu"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        self.capture("home-create-header", in: app)
        create.tap()
        XCTAssertTrue(app.buttons["New Chat"].waitForExistence(timeout: 5))
        self.capture("home-create-menu", in: app)
        app.buttons["New Automation"].tap()
        XCTAssertTrue(app.buttons["automation.save"].waitForExistence(timeout: 5))
        self.capture("menu-editor", in: app)
        app.buttons["Cancel"].tap()
        create.tap()
        app.buttons["New Agent"].tap()
        XCTAssertTrue(app.textFields["CreateAgent.Name"].waitForExistence(timeout: 5))
        app.buttons["CreateAgent.Close"].tap()
        create.tap()
        app.buttons["New Chat"].tap()
        let input = app.textViews["chat-message-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        app.typeText("New draft")
        XCTAssertEqual(input.value as? String, "New draft")
    }

    func testHomeCreatesAgentAndOpensChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        XCTAssertTrue(tabs["Home"].waitForExistence(timeout: 30))
        tabs["Home"].tap()
        let create = app.buttons["Home.CreateMenu"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Home.CreateAgent"].exists)
        self.capture("home-create", in: app)
        create.tap()
        app.buttons["New Agent"].tap()
        let submit = app.buttons["CreateAgent.Submit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertFalse(submit.isEnabled)
        let name = app.textFields["CreateAgent.Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        self.capture("create-sheet", in: app)
        name.tap()
        app.typeText("Scout")
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(tabs["Scout"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Scout"].isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["chat-message-input"].firstMatch.waitForExistence(timeout: 5))
        self.capture("created-chat", in: app)
    }

    func testPhoneChatTabFollowsSelectedAgent() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture",
            "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        XCTAssertTrue(tabs["Molty"].waitForExistence(timeout: 30))
        tabs["Home"].tap()
        let task = app.buttons["Home.Working.agent:research:main"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        task.tap()
        XCTAssertTrue(tabs["Research"].waitForExistence(timeout: 5))
        XCTAssertFalse(tabs["Molty"].exists)
        XCTAssertTrue(tabs["Research"].isSelected)
        self.capture("tabs-research", in: app)
    }

    func testFreshChatAgentCarousel() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light", "--openclaw-empty-chat-fixture",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        XCTAssertTrue(tabs["Molty"].waitForExistence(timeout: 30))
        self.swipeOpenSessionDrawer(in: app)
        let newChat = app.buttons["New Chat"].firstMatch
        XCTAssertTrue(newChat.wait(for: \.isHittable, toEqual: true, timeout: 5))
        newChat.tap()
        let picker = app.buttons["chat-draft-agent-picker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        let input = app.textViews["chat-message-input"].firstMatch
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        self.capture("fresh-initial", in: app)
        app.typeText("Review the launch")
        let center = picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: -80))
        let left = center.withOffset(CGVector(dx: -100, dy: 0))
        let right = center.withOffset(CGVector(dx: 100, dy: 0))
        right.press(forDuration: 0.05, thenDragTo: left)
        XCTAssertTrue(picker.wait(for: \.label, toEqual: "Research", timeout: 5))
        XCTAssertEqual(input.value as? String, "Review the launch")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        self.capture("fresh-research", in: app)
        left.press(forDuration: 0.05, thenDragTo: right)
        XCTAssertTrue(picker.wait(for: \.label, toEqual: "Molty", timeout: 5))
        picker.tap()
        let automation = app.buttons["Automation"].firstMatch
        XCTAssertTrue(automation.waitForExistence(timeout: 5))
        automation.tap()
        XCTAssertTrue(picker.wait(for: \.label, toEqual: "Automation", timeout: 5))
        XCTAssertEqual(input.value as? String, "Review the launch")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38)).tap()
        XCTAssertTrue(tabs["Automation"].waitForExistence(timeout: 5))
        self.capture("fresh-dropdown", in: app)
        tabs["Automation"].press(forDuration: 0.8)
        let research = app.buttons["PhoneBar.Agent.research"]
        XCTAssertTrue(research.waitForExistence(timeout: 5))
        research.tap()
        XCTAssertTrue(picker.wait(for: \.label, toEqual: "Research", timeout: 5))
        XCTAssertTrue(tabs["Research"].isSelected)
        self.capture("fresh-switched", in: app)
        XCTAssertEqual(input.value as? String, "Review the launch")
        input.tap()
        app.buttons["chat-send-message"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Review the launch"].waitForExistence(timeout: 5))
    }

    func testPhoneAgentTabLongPressSwitchesChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let molty = tabs["Molty"]
        XCTAssertTrue(molty.waitForExistence(timeout: 20))
        tabs["More"].tap()
        XCTAssertTrue(app.buttons["RootTabs.Sidebar.GatewaySettings"].waitForExistence(timeout: 5))
        molty.press(forDuration: 0.8)
        let research = app.buttons["PhoneBar.Agent.research"]
        XCTAssertTrue(research.waitForExistence(timeout: 5))
        let main = app.buttons["PhoneBar.Agent.main"]
        XCTAssertTrue(main.isSelected)
        let mainFrame = main.frame
        self.capture("agent-quick-switch", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(research.waitForNonExistence(timeout: 5))
        XCTAssertTrue(tabs["More"].isSelected)
        molty.press(forDuration: 0.8)
        XCTAssertTrue(research.waitForExistence(timeout: 5))
        research.tap()
        XCTAssertTrue(tabs["Research"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Research"].isSelected)
        XCTAssertTrue(app.descendants(matching: .any)["chat-message-input"].firstMatch.waitForExistence(timeout: 5))
        self.capture("agent-switched", in: app)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let target = origin.withOffset(CGVector(dx: mainFrame.midX, dy: mainFrame.midY))
        let start = tabs["Research"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.8, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(molty.waitForExistence(timeout: 5))
        XCTAssertTrue(molty.isSelected)
    }

    func testPhoneTabHoldFollowsFinger() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat"]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let home = tabs["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        home.tap()
        XCTAssertTrue(app.buttons["Home.Search"].waitForExistence(timeout: 5))
        let center = CGVector(dx: 0.5, dy: 0.5)
        let avatar = tabs["Molty"].coordinate(withNormalizedOffset: center)
        let start = home.coordinate(withNormalizedOffset: center)
        start.press(forDuration: 0.65, thenDragTo: avatar, withVelocity: .slow, thenHoldForDuration: 0.08)
        self.capture("held-from-home", in: app)
        let research = app.buttons["PhoneBar.Agent.research"]
        XCTAssertTrue(research.waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        XCTAssertTrue(research.waitForNonExistence(timeout: 3))
        XCTAssertTrue(home.isSelected)
        let drift = avatar.withOffset(CGVector(dx: 16, dy: -12))
        avatar.press(forDuration: 0.12, thenDragTo: drift, withVelocity: .slow, thenHoldForDuration: 0.35)
        XCTAssertTrue(research.waitForExistence(timeout: 3))
        research.tap()
        XCTAssertTrue(tabs["Research"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Research"].isSelected)
        let more = tabs["More"].coordinate(withNormalizedOffset: center)
        more.press(forDuration: 0.65, thenDragTo: start)
        XCTAssertTrue(home.isSelected)
        XCTAssertFalse(research.exists)
        start.press(forDuration: 0.05, thenDragTo: tabs["Research"].coordinate(withNormalizedOffset: center))
        XCTAssertTrue(tabs["Research"].isSelected)
        XCTAssertFalse(research.exists)
    }

    func testPhoneTabSelectionFollowsDrag() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "dark",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let agent = tabs["Molty"]
        XCTAssertTrue(agent.waitForExistence(timeout: 30))
        let home = tabs["Home"]
        agent.press(forDuration: 0.3, thenDragTo: home)
        XCTAssertTrue(app.buttons["Home.Search"].waitForExistence(timeout: 5))
        XCTAssertTrue(home.isSelected)
        let list = app.scrollViews.containing(.button, identifier: "Home.Search").firstMatch
        XCTAssertGreaterThan(list.frame.maxY, home.frame.midY)
        self.capture("glass-home-dark", in: app)
        home.press(forDuration: 0.3, thenDragTo: tabs["More"])
        XCTAssertTrue(app.buttons["RootTabs.Sidebar.GatewaySettings"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["More"].isSelected)
        self.capture("glass-more-dark", in: app)
        app.swipeUp()
        let terminal = app.buttons["Terminal"].firstMatch
        XCTAssertTrue(terminal.isHittable)
        XCTAssertLessThanOrEqual(terminal.frame.maxY, home.frame.minY)
    }

    private func swipeOpenSessionDrawer(in app: XCUIApplication) {
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.55))
        let inside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.55))
        edge.press(forDuration: 0.05, thenDragTo: inside)
    }

    func testSidebarAgentFilterIsIndependentOfChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture", "--openclaw-ui-test-readiness",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let sidebar = app.buttons["RootTabs.Sidebar.Show"].firstMatch
        let selector = app.buttons["RootTabs.Sidebar.AgentSelector"].firstMatch
        let notes = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Interview notes")).firstMatch
        let mapping = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "iOS mapping")).firstMatch
        let readiness = app.descendants(matching: .any)["RootTabs.Ready"].firstMatch
        self.expectation(for: NSPredicate(format: "value == %@", "ready:chat"), evaluatedWith: readiness)
        self.waitForExpectations(timeout: 30)
        func openSidebar(filteredBy name: String) {
            self.swipeOpenSessionDrawer(in: app)
            XCTAssertTrue(selector.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertEqual(selector.value as? String, name)
        }
        XCTAssertTrue(sidebar.waitForExistence(timeout: 30))
        openSidebar(filteredBy: "All agents")
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(mapping.exists)
        self.capture("drawer-default", in: app)
        XCTAssertTrue(notes.label.contains("Research"), notes.label)
        XCTAssertTrue(mapping.label.contains("Molty"), mapping.label)
        selector.tap()
        let research = app.buttons["Research"].firstMatch
        XCTAssertTrue(research.waitForExistence(timeout: 5))
        self.capture("drawer-agents", in: app)
        research.tap()
        XCTAssertTrue(mapping.waitForNonExistence(timeout: 5))
        XCTAssertTrue(notes.isHittable)
        XCTAssertFalse(notes.label.contains("Research"), notes.label)
        self.capture("drawer-filtered", in: app)
        app.buttons["RootTabs.Sidebar.Hide"].tap()
        XCTAssertTrue(tabs["Molty"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Molty"].isSelected)
        openSidebar(filteredBy: "Research")
        XCTAssertTrue(notes.wait(for: \.isHittable, toEqual: true, timeout: 5))
        notes.tap()
        XCTAssertTrue(tabs["Research"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Research"].isSelected)
        tabs["Research"].press(forDuration: 0.8)
        let molty = app.buttons["PhoneBar.Agent.main"]
        XCTAssertTrue(molty.waitForExistence(timeout: 5))
        molty.tap()
        XCTAssertTrue(tabs["Molty"].waitForExistence(timeout: 5))
        openSidebar(filteredBy: "Research")
        XCTAssertFalse(mapping.exists)
        self.capture("drawer-after-switch", in: app)
        selector.tap()
        let allAgents = app.buttons["All agents"].firstMatch
        self.capture("drawer-reset-menu", in: app)
        XCTAssertTrue(allAgents.waitForExistence(timeout: 5))
        allAgents.tap()
        XCTAssertTrue(mapping.waitForExistence(timeout: 5))
        XCTAssertTrue(notes.label.contains("Research"), notes.label)
        if !mapping.isHittable { notes.swipeUp() }
        mapping.tap()
        XCTAssertTrue(tabs["Molty"].waitForExistence(timeout: 5))
        openSidebar(filteredBy: "All agents")
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
    }

    func testPhoneSessionDrawerOpensFromHomeAndChat() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        XCTAssertTrue(tabs["Home"].waitForExistence(timeout: 30))
        tabs["Home"].tap()
        XCTAssertTrue(app.buttons["Home.Search"].waitForExistence(timeout: 5))
        self.capture("home-sidebar-button", in: app)
        let sidebar = app.buttons["RootTabs.Sidebar.Show"].firstMatch
        XCTAssertTrue(sidebar.isHittable)
        XCTAssertFalse(app.staticTexts["Home"].exists)
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.55))
        let inside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.55))
        sidebar.tap()
        let search = app.buttons["RootTabs.Sidebar.Search"]
        let pinned = app.buttons["RootTabs.Sidebar.PinnedSection"]
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let filter = app.buttons["RootTabs.Sidebar.StatusScope"]
        XCTAssertTrue(filter.waitForExistence(timeout: 5))
        XCTAssertEqual(filter.value as? String, "Active")
        self.capture("session-drawer", in: app)
        filter.tap()
        let snoozed = app.buttons["Snoozed"]
        XCTAssertTrue(snoozed.waitForExistence(timeout: 5))
        self.capture("drawer-status-menu", in: app)
        snoozed.tap()
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 5))
        XCTAssertEqual(filter.value as? String, "Snoozed")
        XCTAssertTrue(app.staticTexts["No snoozed sessions"].waitForExistence(timeout: 5))
        self.capture("drawer-snoozed", in: app)
        filter.tap()
        let automations = app.buttons["Automations"].firstMatch
        XCTAssertTrue(automations.waitForExistence(timeout: 5))
        automations.tap()
        XCTAssertEqual(filter.value as? String, "Automations")
        XCTAssertTrue(app.staticTexts["No automation sessions"].waitForExistence(timeout: 5))
        filter.tap()
        let active = app.buttons["Active"]
        XCTAssertTrue(active.waitForExistence(timeout: 5))
        active.tap()
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["RootTabs.Sidebar.MorePages"].exists)
        XCTAssertFalse(app.buttons["RootTabs.Sidebar.GatewaySettings"].exists)
        inside.press(forDuration: 0.05, thenDragTo: edge)
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 5))
        XCTAssertFalse(search.isHittable)
        XCTAssertTrue(tabs["Home"].isSelected)
        edge.press(forDuration: 0.05, thenDragTo: inside)
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        let pinnedChat = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "🎨 OpenClaw avatar")).firstMatch
        XCTAssertTrue(pinnedChat.label.contains("Molty"), pinnedChat.label)
        pinnedChat.tap()
        XCTAssertTrue(pinned.waitForNonExistence(timeout: 5))
        XCTAssertTrue(tabs["Molty"].isSelected)
        XCTAssertTrue(app.staticTexts["chat-header-title"].waitForExistence(timeout: 5))
        edge.press(forDuration: 0.05, thenDragTo: inside)
        self.capture("drawer-from-chat", in: app)
        XCTAssertTrue(pinned.waitForExistence(timeout: 5))
        search.tap()
        XCTAssertTrue(app.textFields["Search.Field"].waitForExistence(timeout: 5))
        app.buttons["Search.Close"].tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(filter.isHittable)
        XCTAssertFalse(app.buttons["RootTabs.Sidebar.ViewAllSessions"].exists)
    }

    func testPhoneSidebarScrollsToOlderSessions() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture", "--openclaw-long-session-history",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let show = app.buttons["RootTabs.Sidebar.Show"].firstMatch
        let selector = app.buttons["RootTabs.Sidebar.AgentSelector"].firstMatch
        let pinned = app.buttons["RootTabs.Sidebar.PinnedSection"]
        XCTAssertTrue(show.waitForExistence(timeout: 30))
        show.tap()
        XCTAssertTrue(selector.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(pinned.wait(for: \.isHittable, toEqual: true, timeout: 5))
        self.capture("history-start", in: app)
        XCTAssertFalse(app.buttons["RootTabs.Sidebar.ViewAllSessions"].exists)
        let older = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Project review 28")).firstMatch
        XCTAssertFalse(older.exists)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.76))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.25))
        for _ in 0..<9 {
            if older.exists, older.isHittable { break }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(older.wait(for: \.isHittable, toEqual: true, timeout: 5))
        self.capture("history-end", in: app)
        older.tap()
        XCTAssertTrue(app.staticTexts["chat-header-title"].wait(for: \.label, toEqual: "Project review 28", timeout: 5))
        XCTAssertTrue(show.wait(for: \.isHittable, toEqual: true, timeout: 5))
        self.swipeOpenSessionDrawer(in: app)
        XCTAssertTrue(older.wait(for: \.isHittable, toEqual: true, timeout: 5))
        self.capture("history-return", in: app)
        selector.tap()
        XCTAssertTrue(app.buttons["Research"].firstMatch.waitForExistence(timeout: 5))
        let molty = try XCTUnwrap(app.buttons.matching(identifier: "Molty").allElementsBoundByIndex
            .first(where: \.isHittable))
        molty.tap()
        XCTAssertTrue(pinned.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(selector.value as? String, "Molty")
        XCTAssertTrue(older.waitForNonExistence(timeout: 5))
        self.capture("history-reset", in: app)
    }

    func testDragMorePagesIntoPhoneBar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let more = tabs["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        let center = CGVector(dx: 0.5, dy: 0.5)
        func drag(_ page: String, onto tab: String) {
            let tile = app.scrollViews.buttons[page].firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 5))
            tile.coordinate(withNormalizedOffset: center).press(
                forDuration: 0.6, thenDragTo: tabs[tab].coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.3)
            XCTAssertTrue(tabs[page].waitForExistence(timeout: 5))
            XCTAssertTrue(tile.waitForNonExistence(timeout: 5))
        }
        XCTAssertTrue(app.scrollViews.buttons["Usage"].firstMatch.waitForExistence(timeout: 5))
        self.capture("tabs-before-drag", in: app)
        drag("Usage", onto: "More")
        XCTAssertEqual(tabs.count, 4)
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        drag("Automations", onto: "More")
        XCTAssertEqual(tabs.count, 5)
        XCTAssertTrue(more.isSelected)
        self.capture("tabs-customized", in: app)
        drag("Files", onto: "Automations")
        XCTAssertFalse(tabs["Automations"].exists)
        XCTAssertTrue(app.scrollViews.buttons["Automations"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(tabs.count, 5)
        done.tap()
        tabs["Usage"].tap()
        XCTAssertTrue(app.navigationBars["Usage"].waitForExistence(timeout: 5))
        XCTAssertTrue(tabs["Usage"].isSelected)
        app.terminate()
        app.launch()
        XCTAssertTrue(tabs["Usage"].waitForExistence(timeout: 30))
        XCTAssertTrue(tabs["Files"].exists)
        more.tap()
        XCTAssertTrue(app.scrollViews.buttons["Automations"].firstMatch.waitForExistence(timeout: 5))
        for page in ["Usage", "Files"] {
            let tile = app.scrollViews.buttons[page].firstMatch
            XCTAssertFalse(tile.exists)
            self.pullTab(tabs[page])
            XCTAssertTrue(tabs[page].waitForNonExistence(timeout: 5))
            XCTAssertTrue(tile.waitForExistence(timeout: 5))
        }
        XCTAssertEqual(tabs.count, 3)
    }

    func testReorderCustomTabsInPhoneBar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let more = tabs["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        for page in ["Usage", "Files"] {
            let tile = app.scrollViews.buttons[page].firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 5))
            tile.press(forDuration: 0.8)
            app.buttons["Add to Tab Bar"].tap()
            XCTAssertTrue(tabs[page].waitForExistence(timeout: 5))
        }
        let usage = tabs["Usage"]
        let files = tabs["Files"]
        func slide(_ source: XCUIElement, to target: XCUIElement, hold: TimeInterval) {
            let center = CGVector(dx: 0.5, dy: 0.5)
            source.coordinate(withNormalizedOffset: center).press(
                forDuration: hold, thenDragTo: target.coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.4)
        }
        XCTAssertLessThan(usage.frame.midX, files.frame.midX)
        self.capture("order-before", in: app)
        slide(usage, to: files, hold: 0.5)
        self.capture("order-after", in: app)
        XCTAssertLessThan(files.frame.midX, usage.frame.midX)
        XCTAssertTrue(more.isSelected)
        slide(usage, to: more, hold: 0.5)
        XCTAssertLessThan(files.frame.midX, usage.frame.midX)
        XCTAssertLessThan(usage.frame.midX, more.frame.midX)
        app.terminate()
        app.launch()
        XCTAssertTrue(usage.waitForExistence(timeout: 30))
        XCTAssertLessThan(files.frame.midX, usage.frame.midX)
        slide(files, to: usage, hold: 0.05)
        XCTAssertTrue(usage.isSelected)
        XCTAssertLessThan(files.frame.midX, usage.frame.midX)
        slide(usage, to: files, hold: 0.5)
        XCTAssertTrue(usage.isSelected)
        XCTAssertLessThan(usage.frame.midX, files.frame.midX)
        more.tap()
        app.scrollViews.buttons["Workboard"].firstMatch.press(forDuration: 0.8)
        app.buttons["Reorder"].tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        slide(files, to: usage, hold: 0.05)
        XCTAssertLessThan(files.frame.midX, usage.frame.midX)
        done.tap()
        self.pullTab(usage)
        self.pullTab(files)
        XCTAssertEqual(tabs.count, 3)
    }

    func testReorderMoreAndDockPage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let more = tabs["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        let tiles = app.scrollViews.buttons
        let usage = tiles["Usage"].firstMatch
        let workboard = tiles["Workboard"].firstMatch
        let files = tiles["Files"].firstMatch
        XCTAssertTrue(usage.waitForExistence(timeout: 5))
        func openUsageAndReturn() {
            usage.tap()
            let opened = app.navigationBars["Usage"].waitForExistence(timeout: 5)
            self.capture("more-tile-tapped", in: app)
            XCTAssertTrue(opened)
            app.navigationBars["Usage"].buttons.firstMatch.tap()
            XCTAssertTrue(usage.waitForExistence(timeout: 5))
        }
        openUsageAndReturn()
        let done = app.buttons["Done"].firstMatch
        let center = CGVector(dx: 0.5, dy: 0.5)
        func move(_ page: XCUIElement, to target: XCUIElement, hold: TimeInterval = 0.25) {
            page.coordinate(withNormalizedOffset: center).press(
                forDuration: hold, thenDragTo: target.coordinate(withNormalizedOffset: center),
                withVelocity: .slow, thenHoldForDuration: 0.65)
        }
        move(usage, to: workboard, hold: 0.6)
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertLessThan(usage.frame.midX, workboard.frame.midX)
        let originalFrame = files.frame
        move(files, to: more)
        XCTAssertTrue(tabs["Files"].waitForExistence(timeout: 5))
        XCTAssertTrue(files.waitForNonExistence(timeout: 5))
        self.capture("reorder-docked", in: app)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        self.capture("more-with-files-tab", in: app)
        XCTAssertFalse(files.exists)
        self.pullTab(tabs["Files"])
        XCTAssertTrue(tabs["Files"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertEqual(files.frame.midX, originalFrame.midX, accuracy: 1)
        XCTAssertEqual(files.frame.midY, originalFrame.midY, accuracy: 1)
        self.capture("more-files-returned", in: app)
        app.terminate()
        app.launch()
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        XCTAssertTrue(usage.waitForExistence(timeout: 5))
        XCTAssertLessThan(usage.frame.midX, workboard.frame.midX)
        workboard.press(forDuration: 0.8)
        self.capture("reorder-menu", in: app)
        app.buttons["Reorder"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        move(workboard, to: usage)
        XCTAssertLessThan(workboard.frame.midX, usage.frame.midX)
        openUsageAndReturn()
        XCTAssertFalse(done.exists)
        workboard.press(forDuration: 0.8)
        app.buttons["Reorder"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.78)).tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(workboard.isHittable)
    }

    private func pullTab(_ tab: XCUIElement, distance: CGFloat = 150, hold: TimeInterval = 0.4) {
        let start = tab.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(
            forDuration: hold, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
            withVelocity: .slow, thenHoldForDuration: 0.15)
    }

    func testPullCustomTabsOutOfPhoneBar() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        let more = tabs["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        for page in ["Usage", "Files"] {
            let tile = app.scrollViews.buttons[page].firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 5))
            tile.press(forDuration: 0.8)
            let add = app.buttons["Add to Tab Bar"]
            XCTAssertTrue(add.waitForExistence(timeout: 5))
            add.tap()
            XCTAssertTrue(tabs[page].waitForExistence(timeout: 5))
            XCTAssertTrue(tile.waitForNonExistence(timeout: 5))
        }
        self.capture("tabs-before-pull", in: app)
        self.pullTab(tabs["Files"], distance: 42)
        XCTAssertTrue(more.isSelected)
        XCTAssertEqual(tabs.count, 5)
        XCTAssertFalse(app.scrollViews.buttons["Files"].firstMatch.exists)
        let first = app.scrollViews.buttons["Workboard"].firstMatch
        let target = first.frame
        let center = CGVector(dx: 0.5, dy: 0.5)
        tabs["Files"].coordinate(withNormalizedOffset: center).press(
            forDuration: 0.4, thenDragTo: first.coordinate(withNormalizedOffset: center),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(tabs["Files"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(more.isSelected)
        let files = app.scrollViews.buttons["Files"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        self.capture("tabs-after-pull", in: app)
        XCTAssertEqual(files.frame.midX, target.midX, accuracy: 1)
        XCTAssertEqual(files.frame.midY, target.midY, accuracy: 1)
        tabs["Usage"].tap()
        XCTAssertTrue(app.navigationBars["Usage"].waitForExistence(timeout: 5))
        self.pullTab(tabs["Usage"], hold: 0.05)
        XCTAssertTrue(tabs["Usage"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(more.isSelected)
        XCTAssertTrue(app.scrollViews.buttons["Usage"].firstMatch.waitForExistence(timeout: 5))
        self.pullTab(more)
        XCTAssertEqual(tabs.count, 3)
        XCTAssertTrue(more.isSelected)
        app.terminate()
        app.launch()
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        XCTAssertEqual(tabs.count, 3)
        more.tap()
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertEqual(files.frame.midX, target.midX, accuracy: 1)
        XCTAssertEqual(files.frame.midY, target.midY, accuracy: 1)
        let last = app.scrollViews.buttons["Terminal"].firstMatch
        let lastSlot = last.frame
        files.press(forDuration: 0.8)
        app.buttons["Add to Tab Bar"].tap()
        XCTAssertTrue(tabs["Files"].waitForExistence(timeout: 5))
        let end = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: lastSlot.midX, dy: lastSlot.midY))
        tabs["Files"].coordinate(withNormalizedOffset: center).press(
            forDuration: 0.4, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(tabs["Files"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertEqual(files.frame.midX, lastSlot.midX, accuracy: 1)
        XCTAssertEqual(files.frame.midY, lastSlot.midY, accuracy: 1)
        self.capture("tabs-last-slot", in: app)
    }

    func testMoreGridStaysStillWhileDragging() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
        ]
        app.launch()
        defer { app.terminate() }
        let more = self.phoneTabs(in: app)["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        let tiles = app.scrollViews.buttons
        let first = tiles["Workboard"].firstMatch
        let usage = tiles["Usage"].firstMatch
        let activity = tiles["Activity"].firstMatch
        XCTAssertTrue(activity.waitForExistence(timeout: 5))
        let top = first.frame.minY
        let start = activity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let target = usage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        self.capture("grid-before-lift", in: app)
        start.press(forDuration: 0.4, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.3)
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        self.capture("grid-after-drop", in: app)
        XCTAssertEqual(first.frame.minY, top, accuracy: 1)
        XCTAssertLessThan(activity.frame.minY, usage.frame.minY)
        activity.press(forDuration: 0.25, thenDragTo: tiles["Automations"].firstMatch)
        done.tap()
        let initialY = activity.frame.midY
        app.swipeUp()
        XCTAssertLessThan(activity.frame.midY, initialY)
    }

    func testMoreGridPinsAndUnpinsPagesOnHome() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let tabs = self.phoneTabs(in: app)
        XCTAssertTrue(tabs["More"].waitForExistence(timeout: 30))
        tabs["More"].tap()
        let workboard = app.buttons["Workboard"].firstMatch
        let usage = app.buttons["Usage"].firstMatch
        XCTAssertTrue(workboard.waitForExistence(timeout: 5))
        self.capture("more-grid", in: app)
        XCTAssertEqual(workboard.frame.minY, usage.frame.minY, accuracy: 1)
        XCTAssertLessThan(workboard.frame.midX, usage.frame.midX)
        XCTAssertFalse(app.scrollViews.buttons["All Sessions"].exists)
        XCTAssertGreaterThan(app.buttons["Activity"].firstMatch.frame.minY, workboard.frame.maxY)
        let hold = workboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        hold.press(
            forDuration: 0.38, thenDragTo: hold.withOffset(CGVector(dx: 6, dy: 3)),
            withVelocity: .slow, thenHoldForDuration: 0.55)
        XCTAssertTrue(app.buttons["Pin"].waitForExistence(timeout: 5))
        self.capture("more-grid-menu", in: app)
        app.buttons["Pin"].tap()
        XCTAssertEqual(workboard.value as? String, "Pinned")
        tabs["Home"].tap()
        XCTAssertTrue(app.buttons["Workboard"].waitForExistence(timeout: 5))
        tabs["More"].tap()
        workboard.press(forDuration: 0.8)
        app.buttons["Unpin"].tap()
        XCTAssertEqual(workboard.value as? String, "Not pinned")
        tabs["Home"].tap()
        XCTAssertTrue(app.buttons["Workboard"].waitForNonExistence(timeout: 5))
    }

    func testMoreSwipeOpensSessionDrawer() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-session-states-fixture",
            "--openclaw-initial-destination", "chat", "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let more = self.phoneTabs(in: app)["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        XCTAssertTrue(app.buttons["RootTabs.Sidebar.GatewaySettings"].waitForExistence(timeout: 5))
        let drawer = app.buttons["RootTabs.Sidebar.Hide"]
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.52))
        let inside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.78, dy: 0.52))
        self.capture("more-start", in: app)
        edge.press(forDuration: 0.05, thenDragTo: inside)
        let opened = drawer.waitForExistence(timeout: 5)
        self.capture("more-edge-swipe", in: app)
        XCTAssertTrue(opened)
        inside.press(forDuration: 0.05, thenDragTo: edge)
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 5))
        XCTAssertTrue(more.isSelected)
        let rowY = app.scrollViews.buttons["Workboard"].firstMatch.frame.midY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: 32, dy: rowY))
        let end = origin.withOffset(CGVector(dx: app.frame.width * 0.78, dy: rowY))
        start.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(drawer.waitForExistence(timeout: 5))
        self.capture("more-grid-swipe", in: app)
        drawer.tap()
        XCTAssertTrue(drawer.waitForNonExistence(timeout: 5))
        XCTAssertTrue(more.isSelected)
    }

    func testMoreHeaderOpensSettingsAndGateway() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode", "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let more = self.phoneTabs(in: app)["More"]
        XCTAssertTrue(more.waitForExistence(timeout: 30))
        more.tap()
        let bar = app.navigationBars.containing(.button, identifier: "RootTabs.Sidebar.GatewaySettings").firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertFalse(bar.staticTexts["More"].exists)
        self.capture("more-header", in: app)
        let sidebar = bar.buttons["RootTabs.Sidebar.Show"]
        XCTAssertTrue(sidebar.isHittable)
        XCTAssertLessThan(sidebar.frame.maxX, bar.frame.midX)
        sidebar.tap()
        let dismiss = app.buttons["RootTabs.Sidebar.Hide"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["RootTabs.Sidebar.Search"].waitForExistence(timeout: 5))
        self.capture("more-drawer", in: app)
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
        XCTAssertTrue(more.isSelected)
        let gateway = bar.buttons["RootTabs.Sidebar.GatewaySettings"]
        let settings = bar.buttons["RootTabs.Sidebar.Destination.settings"]
        XCTAssertTrue(gateway.isHittable)
        XCTAssertTrue(settings.isHittable)
        XCTAssertGreaterThan(gateway.frame.minX, bar.frame.midX)
        XCTAssertLessThanOrEqual(gateway.frame.maxX, settings.frame.minX)
        settings.tap()
        let close = app.buttons["SettingsHub.Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let connection = app.navigationBars.containing(.staticText, identifier: "Settings.Title.gateway").firstMatch
        let hub = app.descendants(matching: .any)["SettingsHub.Native"]
        let gatewayRow = hub.buttons["SettingsHub.Gateway"]
        for _ in 0..<4 where !gatewayRow.isHittable { hub.swipeUp() }
        gatewayRow.tap()
        XCTAssertTrue(connection.waitForExistence(timeout: 5))
        connection.buttons["BackButton"].tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(gateway.waitForExistence(timeout: 5))
        gateway.tap()
        XCTAssertTrue(connection.waitForExistence(timeout: 5))
        XCTAssertFalse(connection.buttons["BackButton"].exists)
        XCTAssertTrue(close.isHittable)
        self.capture("more-gateway", in: app)
        close.tap()
        XCTAssertTrue(gateway.waitForExistence(timeout: 5))
        XCTAssertTrue(more.isSelected)
    }

    func testPhoneTabsPreserveDraftAndNavigateMore() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "iPhone tabs")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-screenshot-mode",
            "--openclaw-initial-destination", "chat",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        defer { app.terminate() }
        let input = app.descendants(matching: .any)["chat-message-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 30))
        let tabs = self.phoneTabs(in: app)
        XCTAssertEqual(tabs.count, 3)
        let agent = tabs.element(boundBy: 1)
        XCTAssertTrue(agent.isSelected)
        XCTAssertEqual(agent.label, "Molty")
        XCTAssertLessThanOrEqual(input.frame.maxY, agent.frame.minY)
        let sidebar = app.buttons["RootTabs.Sidebar.Show"]
        XCTAssertTrue(sidebar.isHittable)
        let composer = app.otherElements["chat-composer-surface"].firstMatch
        let barHeight = app.descendants(matching: .any)["RootTabs.PhoneBar"].firstMatch.frame.height
        self.capture("composer-at-rest", in: app)
        XCTAssertEqual(composer.frame.height, barHeight, accuracy: 1)
        input.tap()
        let draft = "Review the release notes and list the changes that need another look before we ship."
        app.typeText(draft)
        XCTAssertGreaterThan(composer.frame.height, barHeight)
        self.capture("tabs-typing", in: app)
        if app.keyboards.firstMatch.exists {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        tabs["Home"].tap()
        XCTAssertTrue(app.buttons["Home.Search"].waitForExistence(timeout: 5))
        self.capture("home-quiet", in: app)
        tabs["More"].tap()
        XCTAssertTrue(app.buttons["RootTabs.Sidebar.GatewaySettings"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.sheets.firstMatch.exists)
        self.capture("tabs-more", in: app)
        app.buttons["Usage"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars.buttons.element(boundBy: 0).waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["RootTabs.Sidebar.GatewaySettings"].waitForExistence(timeout: 5))
        agent.tap()
        self.assertDraft(draft, in: input)
        XCTAssertEqual(composer.frame.height, barHeight, accuracy: 1)
        self.capture("composer-draft-at-rest", in: app)
        XCTAssertTrue(sidebar.isHittable)
        sidebar.tap()
        let dismiss = app.buttons["RootTabs.Sidebar.Hide"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 5))
        self.capture("open-draft", in: app)
        dismiss.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        self.assertDraft(draft, in: input)
        agent.tap()
        XCTAssertGreaterThan(composer.frame.height, barHeight)
        self.assertDraft(draft, in: input)
        app.typeText(" Next")
        self.assertDraft(draft + " Next", in: input)
        self.capture("composer-agent-retap", in: app)
    }

    /// Synthetic conversation content is used only to exercise native interaction.
    /// This test deliberately does not attach screenshots as product evidence.
    func testChatDraftAndFocusSurviveRotationAndWideSidebarToggles() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-initial-destination", "chat",
            "--openclaw-screenshot-mode",
            "--openclaw-ui-test-readiness",
            "--openclaw-appearance", "light",
        ]
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        try self.requireExpandedWindow(in: app)
        self.rotateWindow(in: app, portrait: true)
        let usesCompactPortrait = app.windows.firstMatch.frame.width < 800
        let readiness = app.descendants(matching: .any)["RootTabs.Ready"].firstMatch
        XCTAssertTrue(readiness.waitForExistence(timeout: 30))
        self.expectation(for: NSPredicate(format: "value == %@", "ready:chat"), evaluatedWith: readiness)
        self.waitForExpectations(timeout: 15)

        let input = app.descendants(matching: .any)["chat-message-input"].firstMatch
        let show = app.buttons.matching(identifier: "RootTabs.Sidebar.Show").firstMatch
        let hide = app.buttons.matching(identifier: "RootTabs.Sidebar.Hide").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        XCTAssertTrue((usesCompactPortrait ? show : hide).waitForExistence(timeout: 10))
        input.tap()
        // Application-level typing does not re-tap the field: subsequent keystrokes
        // prove that the same composer remains the keyboard's recipient. One
        // identifying key per transition avoids conflating focus with batch typing latency.
        app.typeText("draft")
        self.assertDraft("draft", in: input)

        self.rotateWindow(in: app, portrait: false)
        XCTAssertTrue(hide.waitForExistence(timeout: 10))
        self.assertDraft("draft", in: input)
        app.typeText("1")
        self.assertDraft("draft1", in: input)

        hide.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        self.assertDraft("draft1", in: input)
        let composer = app.otherElements["chat-composer-surface"].firstMatch
        XCTAssertTrue(composer.exists)
        XCTAssertGreaterThan(composer.frame.width, 700)
        XCTAssertLessThanOrEqual(composer.frame.width, 768)
        app.typeText("2")
        self.assertDraft("draft12", in: input)

        show.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 10))
        self.assertDraft("draft12", in: input)
        app.typeText("3")
        self.assertDraft("draft123", in: input)

        self.rotateWindow(in: app, portrait: true)
        XCTAssertTrue((usesCompactPortrait ? show : hide).waitForExistence(timeout: 10))
        self.assertDraft("draft123", in: input)
        app.typeText("4")
        self.assertDraft("draft1234", in: input)
        XCTAssertEqual(hide.exists, !usesCompactPortrait)
    }

    /// Synthetic transport data exercises the real completed and streaming renderers.
    /// No fixture screenshots are attached as product evidence.
    func testAssistantAndStreamingResponsesShareComposerColumn() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-initial-destination", "chat",
            "--openclaw-screenshot-mode", "--openclaw-ui-test-readiness",
            "--openclaw-sidebar-visibility", "hidden",
            "--openclaw-hold-initial-chat-run", "--openclaw-streaming-layout-fixture",
        ]
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        try self.requireExpandedWindow(in: app)
        let composer = app.otherElements["chat-composer-surface"].firstMatch
        let completed = app.descendants(matching: .any)["chat-assistant-message-body"].firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 30))
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        self.rotateWindow(in: app, portrait: false)
        self.assertReply(completed, in: app)
        XCTAssertGreaterThan(completed.frame.width, 700, "Must detect the former 560pt assistant cap")

        let show = app.buttons.matching(identifier: "RootTabs.Sidebar.Show").firstMatch
        let hide = app.buttons.matching(identifier: "RootTabs.Sidebar.Hide").firstMatch
        show.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        self.assertReply(completed, in: app)
        hide.tap()
        XCTAssertTrue(show.waitForExistence(timeout: 5))

        let input = app.descendants(matching: .any)["chat-message-input"].firstMatch
        input.tap()
        input.typeText("Check streaming width")
        app.buttons["chat-send-message"].tap()
        let streaming = app.descendants(matching: .any)["chat-streaming-assistant-body"].firstMatch
        XCTAssertTrue(streaming.waitForExistence(timeout: 10))
        self.assertReply(streaming, in: app)
        XCTAssertGreaterThan(streaming.frame.width, 650, "Must detect the former streaming bubble cap")
        show.tap()
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        self.assertReply(streaming, in: app)
        self.rotateWindow(in: app, portrait: true)
        self.assertReply(streaming, in: app)
    }

    func testTranscriptDragDismissesKeyboardAtComposerTop() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "Phone composer")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = self.launchColumnFixture()
        defer { app.terminate() }
        let input = app.textViews["chat-message-input"]
        XCTAssertTrue(input.waitForExistence(timeout: 30))
        input.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.keys.firstMatch.waitForExistence(timeout: 5))
        let composer = app.otherElements["chat-composer-surface"].firstMatch.frame
        let top = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: composer.midX, dy: composer.minY))
        let start = top.withOffset(CGVector(dx: 0, dy: -120))
        start.press(forDuration: 0.05, thenDragTo: top.withOffset(CGVector(dx: 0, dy: -16)))
        XCTAssertTrue(keyboard.exists)
        let inside = top.withOffset(CGVector(dx: 0, dy: 36))
        XCTAssertLessThan(inside.screenPoint.y, keyboard.frame.minY)
        start.press(forDuration: 0.05, thenDragTo: inside)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 3))
    }

    /// Spec §2: one width rule from the measured pane, on iPhone and on iPad in both orientations.
    func testTranscriptColumnFollowsWidthRule() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = self.launchColumnFixture()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let input = app.descendants(matching: .any)["chat-message-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 30))
        // A long prompt reaches the bubble cap; the fixture's own prompt is a single short line.
        input.tap()
        input.typeText(String(repeating: "Check how wide a long user message may grow. ", count: 6))
        app.buttons["chat-send-message"].tap()
        self.assertColumnGeometry(in: app, context: "portrait")

        // Only iPad landscape is free of horizontal safe areas that the pane excludes.
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        self.rotateWindow(in: app, portrait: false, minimumWidth: 0)
        self.assertColumnGeometry(in: app, context: "landscape")
        let show = app.buttons.matching(identifier: "RootTabs.Sidebar.Show").firstMatch
        let hide = app.buttons.matching(identifier: "RootTabs.Sidebar.Hide").firstMatch
        if hide.exists {
            hide.tap()
            XCTAssertTrue(show.waitForExistence(timeout: 5))
            self.assertColumnGeometry(in: app, context: "landscape-hidden-sidebar")
        }
    }

    /// The width rule ignores text size, and the largest size clips neither the header nor the composer.
    func testTranscriptColumnHoldsAtAccessibilityTextSize() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = self.launchColumnFixture(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let input = app.descendants(matching: .any)["chat-message-input"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 30))
        let window = app.windows.firstMatch.frame
        let identity = app.descendants(matching: .any)["chat-agent-identity"].firstMatch
        let actions = app.buttons["Chat actions"].firstMatch
        let composer = app.otherElements["chat-composer-surface"].firstMatch
        for (name, element) in [("identity", identity), ("actions", actions), ("composer", composer)] {
            XCTAssertTrue(element.waitForExistence(timeout: 5), "\(name) is missing")
            XCTAssertTrue(window.contains(element.frame), "\(name) is clipped: \(element.frame) in \(window)")
        }
        XCTAssertTrue(identity.isHittable)
        XCTAssertTrue(actions.isHittable)
        XCTAssertTrue(input.isHittable)
        self.capture("accessibility-xxxl-column-portrait", in: app)
        self.assertColumnGeometry(in: app, context: "accessibility-xxxl-portrait")
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        self.rotateWindow(in: app, portrait: false, minimumWidth: 0)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(composer.frame), "Composer is clipped in landscape")
        self.assertColumnGeometry(in: app, context: "accessibility-xxxl-landscape")
    }

    private func launchColumnFixture(contentSize: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--openclaw-initial-destination", "chat",
            "--openclaw-screenshot-mode",
            "--openclaw-ui-test-readiness",
            "--openclaw-appearance", "light",
            "--openclaw-long-chat-fixture",
        ] + (contentSize.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        return app
    }

    private func requireExpandedWindow(in app: XCUIApplication) throws {
        try XCTSkipUnless(
            min(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height) >= 500,
            "Requires expanded window space")
    }

    /// Spec §2, restated: the UI test process cannot import the app's `ChatColumnLayout`.
    private static func expectedColumn(paneWidth: CGFloat) -> CGFloat {
        let margin: CGFloat = paneWidth < 700 ? 16 : 24
        return min(768, paneWidth - 2 * margin)
    }

    private static func expectedUserBubbleMax(column: CGFloat) -> CGFloat {
        (column < 600 ? 0.82 : 0.68) * column
    }

    /// A reply spans the column: it ends on the column's trailing edge and starts on its leading
    /// edge, or one avatar gutter (30pt avatar + 8pt gap) inside it where the avatar shows.
    private func assertReply(_ reply: XCUIElement, in app: XCUIApplication, context: String = "") {
        let pane = app.descendants(matching: .any)["chat-transcript"].firstMatch.frame
        let composer = app.otherElements["chat-composer-surface"].firstMatch.frame
        let column = Self.expectedColumn(paneWidth: pane.width)
        let replyFrame = reply.frame
        print("Column \(context): pane=\(pane) column=\(column) composer=\(composer) reply=\(replyFrame)")
        XCTAssertGreaterThan(replyFrame.height, 0, context)
        let compactPhone = UIDevice.current.userInterfaceIdiom == .phone && pane.width < 700
        XCTAssertEqual(composer.width, compactPhone ? pane.width - 16 : column, accuracy: 1, context)
        XCTAssertEqual(composer.midX, pane.midX, accuracy: 1, "\(context): composer is not centred")
        XCTAssertEqual(replyFrame.maxX, pane.midX + column / 2, accuracy: 1, context)
        let gutter = replyFrame.minX - (pane.midX - column / 2)
        XCTAssertTrue(
            abs(gutter) <= 1 || (UIDevice.current.userInterfaceIdiom == .pad && abs(gutter - 38) <= 1),
            "\(context): reply is inset by \(gutter)pt instead of spanning the column")
    }

    private func assertColumnGeometry(in app: XCUIApplication, context: String) {
        let pane = app.descendants(matching: .any)["chat-transcript"].firstMatch
        let reply = app.descendants(matching: .any)["chat-assistant-message-body"].firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 10), context)
        XCTAssertTrue(reply.waitForExistence(timeout: 10), context)
        self.assertReply(reply, in: app, context: context)
        let column = Self.expectedColumn(paneWidth: pane.frame.width)
        let users = app.descendants(matching: .any).matching(identifier: "chat-user-message-body")
            .allElementsBoundByIndex.filter { $0.exists && $0.frame.intersects(pane.frame) }
        XCTAssertFalse(users.isEmpty, "\(context): no user bubble on screen")
        for user in users {
            XCTAssertLessThanOrEqual(
                user.frame.width,
                Self.expectedUserBubbleMax(column: column) + 1,
                "\(context): user bubble exceeds the rule's cap")
            if user.label == "You" {
                XCTAssertEqual(user.frame.maxX, pane.frame.midX + column / 2, accuracy: 1, context)
            } else {
                XCTAssertEqual(user.frame.minX, pane.frame.midX - column / 2, accuracy: 1, context)
            }
        }
        self.capture("column-\(context)", in: app)
    }

    private func assertDraft(_ draft: String, in input: XCUIElement) {
        // Use XCUI's normal snapshot synchronization rather than a second deadline
        // that can expire while a successful accessibility query is still running.
        let started = Date()
        let actual = input.value as? String
        print("Draft snapshot in \(Date().timeIntervalSince(started))s: \(String(describing: actual))")
        XCTAssertEqual(actual, draft)
    }

    private func rotateWindow(in app: XCUIApplication, portrait: Bool, minimumWidth: CGFloat = 800) {
        let window = app.windows.firstMatch
        let orientation = NSPredicate { _, _ in
            MainActor.assumeIsolated {
                let bounds = window.frame
                return portrait
                    ? bounds.width < bounds.height
                    : bounds.width >= minimumWidth && bounds.width > bounds.height
            }
        }
        guard !orientation.evaluate(with: window) else { return }
        // The Duo's inner display can be naturally wide. Toggle the device axis
        // once and verify the active window, rather than assuming portrait is tall.
        switch XCUIDevice.shared.orientation {
        case .landscapeLeft, .landscapeRight:
            XCUIDevice.shared.orientation = .portrait
        default:
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        self.expectation(for: orientation, evaluatedWith: window)
        self.waitForExpectations(timeout: 10)
    }

    private func phoneTabs(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any)["RootTabs.PhoneBar"].children(matching: .button)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        self.add(attachment)
    }
}
