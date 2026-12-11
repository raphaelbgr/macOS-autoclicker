//
//  ActionEditorCombinationTests.swift
//  macOS AutoClickerUITests
//
//  Combination suite for the ActionEditorSheet conditional UI. Each test drives
//  a (triggerType, actionType/clickType, openMethod) combination and asserts
//  which sections / fields are visible, matching the editor's show/hide rules.
//
//  Rules covered (spec):
//   1. Recognition trigger  -> Threshold slider, OCR field, "Reference screenshot".
//   2. After-another-action -> Threshold + OCR hidden; afterActionPicker shown
//      when the timeline has siblings; "Click position" section still shown for
//      click gestures (with Capture Now + position picker).
//   3. Nine gesture types   -> Click section (Position + Repeat count) visible;
//      Drag adds "End position"; Long press adds "Hold duration (ms)";
//      Scroll up/down show the "Scrolls 5 lines per repeat" caption.
//   4. Open app             -> Click section hidden; "Open app" section shown;
//      Spotlight -> "App name"; Tap icon -> "Tap position" + reference section.
//   5. Close app            -> Click section hidden; "Close app" Method picker.
//   6. Phone-only warning   -> shown for Open/Close app, not for gestures.
//   7. Validation           -> Add is disabled with an inline reason until the
//      action can fire (something to match; a position for click gestures).
//   8. Layout               -> at the 1000x650 minimum window the footer
//      (Cancel / Add) stays inside the window, in light and dark.
//

import XCTest

final class ActionEditorCombinationTests: XCTestCase {

    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        isolateStorage(for: app)
        app.launchArguments = ["-uitest-reset", "-uitest-skip-onboarding", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10),
                      "Main window should exist within 10s of launch")
    }

    // MARK: - Rule 1 — Recognition trigger

    func testRecognitionTriggerShowsThresholdOCRAndReferenceSection() throws {
        XCTAssertTrue(openAddActionEditor(), "Add Action editor sheet should open")
        // Default trigger is "When screen matches" (recognition) and default
        // action is a single Click, so the recognition-only fields are shown.
        XCTAssertTrue(app.staticTexts["How exact must it look?"].waitForExistence(timeout: 3),
                      "Match-strictness label should be visible under the recognition trigger")
        XCTAssertTrue(app.sliders.firstMatch.exists,
                      "Threshold slider should be visible under the recognition trigger")
        XCTAssertTrue(anyElement("ocrTextField").exists,
                      "OCR text field (ocrTextField) should be visible under the recognition trigger")
        XCTAssertTrue(app.staticTexts["Screenshot to look for"].exists,
                      "Screenshot section should be visible under the recognition trigger")
    }

    // MARK: - Rule 2 — After another action

    func testAfterTriggerHidesThresholdOCRShowsPickerAndClickPosition() throws {
        // The After-action picker only lists siblings, so create one action first.
        XCTAssertTrue(openAddActionEditor(), "First editor sheet should open to seed the timeline")
        // Add is blocked until the action can fire: use an app action (no
        // position needed) and give it text to watch for.
        XCTAssertTrue(choose(picker: "Action", option: "Open app (for iPhone Mirroring)"),
                      "Should be able to choose Open app for the seed action")
        XCTAssertTrue(typeIntoOCRField("Home"), "Should be able to type OCR text for the seed action")
        XCTAssertTrue(tapAdd(), "First (seed) action should be added via the Add button")
        XCTAssertTrue(app.staticTexts["Trigger"].waitForNonExistence(timeout: 5),
                      "Editor sheet should close after adding the seed action")

        // Open a second editor and switch the Trigger to "After another action".
        XCTAssertTrue(openAddActionEditor(), "Second editor sheet should open")
        XCTAssertTrue(choose(picker: "Type", option: "After another action"),
                      "Should be able to switch the Trigger picker to 'After another action'")

        XCTAssertFalse(app.staticTexts["How exact must it look?"].exists,
                       "Threshold should be HIDDEN under the after-action trigger")
        XCTAssertFalse(app.sliders.firstMatch.exists,
                       "Threshold slider should be HIDDEN under the after-action trigger")
        XCTAssertFalse(anyElement("ocrTextField").exists,
                       "OCR field should be HIDDEN under the after-action trigger")

        XCTAssertTrue(anyElement("afterActionPicker").waitForExistence(timeout: 3),
                      "afterActionPicker should appear when the timeline has other actions")

        // Default action is a click gesture, so the position section stays put,
        // now titled "Click position" (recognition is off).
        XCTAssertTrue(app.staticTexts["Click position"].exists,
                      "Click position section should remain visible for a click gesture under the after-action trigger")
        XCTAssertTrue(app.buttons["Capture Now"].exists,
                      "Capture Now button should remain available in the position section")
    }

    // MARK: - Rule 3 — Gesture types

    func testClickGestureShowsPositionAndRepeatCount() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        // Default Action picker value is "Click".
        XCTAssertTrue(app.staticTexts["Position"].waitForExistence(timeout: 3),
                      "Position row should be visible in the Click section")
        XCTAssertTrue(app.staticTexts["Repeat count"].exists,
                      "Repeat count row should be visible in the Click section")
    }

    func testDragGestureShowsEndPosition() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        XCTAssertTrue(choose(picker: "Action", option: "Drag"),
                      "Should be able to choose Drag from the Action picker")
        XCTAssertTrue(app.staticTexts["End position"].waitForExistence(timeout: 3),
                      "Drag should additionally expose the End position row")
        XCTAssertTrue(app.staticTexts["Position"].exists,
                      "Drag should still show the Position row")
    }

    func testLongPressAndScrollGesturesShowSpecialFields() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")

        XCTAssertTrue(choose(picker: "Action", option: "Long press"),
                      "Should be able to choose Long press")
        XCTAssertTrue(app.staticTexts["Hold duration (ms)"].waitForExistence(timeout: 3),
                      "Long press should expose the Hold duration (ms) row")

        XCTAssertTrue(choose(picker: "Action", option: "Scroll up"),
                      "Should be able to choose Scroll up")
        XCTAssertTrue(scrollLinesCaption().waitForExistence(timeout: 3),
                      "Scroll up should show the 'Scrolls 5 lines per repeat' caption")

        XCTAssertTrue(choose(picker: "Action", option: "Scroll down"),
                      "Should be able to choose Scroll down")
        XCTAssertTrue(scrollLinesCaption().exists,
                      "Scroll down should show the 'Scrolls 5 lines per repeat' caption")
    }

    // MARK: - Rule 4 — Open app

    func testOpenAppSpotlightShowsAppNameAndHidesClick() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        XCTAssertTrue(choose(picker: "Action", option: "Open app (for iPhone Mirroring)"),
                      "Should be able to choose Open app")
        XCTAssertFalse(app.staticTexts["Click"].exists,
                       "Click section should be HIDDEN for an Open app action")
        XCTAssertTrue(app.staticTexts["Open app"].waitForExistence(timeout: 3),
                      "Open app section should be visible")
        // Default open method is Spotlight.
        XCTAssertTrue(anyElement("appNameField").exists,
                      "App name field should be visible under the Spotlight method")
    }

    func testOpenAppTapIconShowsTapPositionAndReferenceSection() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        XCTAssertTrue(choose(picker: "Action", option: "Open app (for iPhone Mirroring)"),
                      "Should be able to choose Open app")
        XCTAssertTrue(choose(picker: "Method", option: "Tap icon (x, y)"),
                      "Should be able to switch the Open app method to Tap icon")
        XCTAssertTrue(app.staticTexts["Tap position"].waitForExistence(timeout: 3),
                      "Tap position row should be visible under the Tap icon method")
        // Reference/position section stays visible (default trigger is recognition,
        // and tap-icon also needsPosition), titled "Screenshot to look for".
        XCTAssertTrue(app.staticTexts["Screenshot to look for"].exists,
                      "Screenshot section should remain visible under the Tap icon method")
    }

    // MARK: - Rule 5 — Close app

    func testCloseAppShowsMethodPickerAndHidesClick() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        XCTAssertTrue(choose(picker: "Action", option: "Close app (for iPhone Mirroring)"),
                      "Should be able to choose Close app")
        XCTAssertFalse(app.staticTexts["Click"].exists,
                       "Click section should be HIDDEN for a Close app action")
        XCTAssertTrue(app.staticTexts["Close app"].waitForExistence(timeout: 3),
                      "Close app section should be visible")
        XCTAssertTrue(app.popUpButtons["closeMethodPicker"].exists,
                      "Close app Method picker should be visible")
    }

    // MARK: - Rule 6 — Phone-only warning note

    func testPhoneOnlyWarningForAppActionsNotGestures() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")

        // Default gesture (Click) -> no warning.
        XCTAssertFalse(phoneOnlyWarning().exists,
                       "Phone-only warning should NOT appear for a click gesture")

        XCTAssertTrue(choose(picker: "Action", option: "Open app (for iPhone Mirroring)"),
                      "Should be able to choose Open app")
        XCTAssertTrue(phoneOnlyWarning().waitForExistence(timeout: 3),
                      "Phone-only warning should appear for Open app")

        XCTAssertTrue(choose(picker: "Action", option: "Close app (for iPhone Mirroring)"),
                      "Should be able to choose Close app")
        XCTAssertTrue(phoneOnlyWarning().exists,
                      "Phone-only warning should appear for Close app")

        XCTAssertTrue(choose(picker: "Action", option: "Click"),
                      "Should be able to switch back to Click")
        XCTAssertFalse(phoneOnlyWarning().exists,
                       "Phone-only warning should NOT appear after switching back to a click gesture")
    }

    // MARK: - Rule 7 — Validation (U06 / U07)

    func testAddIsDisabledWithReasonUntilActionCanFire() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        let add = app.buttons["Add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 3), "Add button should exist")
        XCTAssertFalse(add.isEnabled, "Add must be disabled with nothing to match")
        let reason = anyElement("addDisabledReason")
        XCTAssertTrue(reason.waitForExistence(timeout: 3), "An inline reason should explain why Add is disabled")

        // Something to match now, but a click gesture still has no position.
        XCTAssertTrue(typeIntoOCRField("Next"), "Should be able to type OCR text")
        XCTAssertFalse(add.isEnabled, "Add must stay disabled while a click gesture has no position")
        XCTAssertTrue(reason.exists, "The reason should now ask for a click position")

        // Typing a position unblocks it.
        let x = app.textFields["positionXField"].firstMatch
        XCTAssertTrue(x.waitForExistence(timeout: 3), "X coordinate field should exist")
        XCTAssertTrue(focusAndType("10\t", into: x), "X field should take focus")
        XCTAssertTrue(add.isEnabled, "Add should be enabled once there is text to match and a position")
        XCTAssertFalse(reason.exists, "The reason should disappear once the action is valid")
    }

    func testRecognitionNeedsReferenceOrTextButAppActionsNeedNoPosition() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        XCTAssertTrue(choose(picker: "Action", option: "Open app (for iPhone Mirroring)"),
                      "Should be able to choose Open app")
        let add = app.buttons["Add"].firstMatch
        XCTAssertFalse(add.isEnabled, "Open app with a recognition trigger and nothing to match is blocked")
        XCTAssertTrue(typeIntoOCRField("Home"), "Should be able to type OCR text")
        XCTAssertTrue(add.isEnabled, "Open app (Spotlight) needs no position, so text alone enables Add")
    }

    func testPhoneOnlyActionsHiddenUnlessIPhoneMirroringTarget() throws {
        XCTAssertTrue(openAddActionEditor(iPhoneMirroring: false), "Editor sheet should open")
        let popUp = app.popUpButtons["actionTypePicker"].firstMatch
        XCTAssertTrue(popUp.waitForExistence(timeout: 5), "Gesture picker should exist")
        popUp.click()
        XCTAssertTrue(app.menuItems["Drag"].waitForExistence(timeout: 5), "Gestures should be listed")
        XCTAssertFalse(app.menuItems["Open app (for iPhone Mirroring)"].exists,
                       "Open app must be hidden for a non-iPhone-Mirroring target")
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: - Rule 9 — Interval trigger and custom wait (U01)

    func testIntervalTriggerHidesMatchFieldsAndAddNeedsOnlyAPosition() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        XCTAssertTrue(choose(picker: "Type", option: "Repeatedly, every…"),
                      "Should be able to switch the Trigger picker to the interval option")

        XCTAssertTrue(anyElement("intervalMsField").waitForExistence(timeout: 3),
                      "Interval field should be visible for an interval trigger")
        XCTAssertFalse(app.staticTexts["How exact must it look?"].exists, "Strictness slider must be hidden")
        XCTAssertFalse(app.sliders.firstMatch.exists, "Strictness slider must be hidden")
        XCTAssertFalse(anyElement("ocrTextField").exists, "OCR field must be hidden")
        XCTAssertFalse(anyElement("testMatchButton").exists, "Test match must be hidden")
        XCTAssertFalse(app.staticTexts["Delay before action"].exists, "Delay must be hidden")
        XCTAssertFalse(anyElement("customCooldownToggle").exists, "Custom wait is for screen-match triggers only")
        XCTAssertTrue(app.staticTexts["Click position"].exists, "A click gesture still needs a position")

        // No screenshot or text is needed, only a position.
        let add = app.buttons["Add"].firstMatch
        XCTAssertFalse(add.isEnabled, "Add stays disabled until a click position exists")
        let x = app.textFields["positionXField"].firstMatch
        XCTAssertTrue(x.waitForExistence(timeout: 3), "X coordinate field should exist")
        XCTAssertTrue(focusAndType("10\t", into: x), "X field should take focus")
        XCTAssertTrue(add.isEnabled, "Add should be enabled for interval + click with a position and no screenshot")
    }

    func testCustomWaitToggleShowsCooldownFieldForRecognitionOnly() throws {
        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        let toggle = anyElement("customCooldownToggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 3), "Custom wait toggle should exist for a recognition trigger")
        XCTAssertFalse(anyElement("cooldownMsField").exists, "Wait field is hidden while using the project default")
        toggle.click()
        XCTAssertTrue(anyElement("cooldownMsField").waitForExistence(timeout: 3),
                      "Wait field should appear once Custom wait is on")
    }

    // MARK: - Rule 8 — Footer visible at the minimum window size (D01 / U13)

    func testFooterVisibleAtMinimumWindowSizeLight() throws {
        relaunch(interfaceStyle: "Light")
        try assertFooterVisibleAtMinimumSize(named: "editor-min-light")
    }

    func testFooterVisibleAtMinimumWindowSizeDark() throws {
        relaunch(interfaceStyle: "Dark")
        try assertFooterVisibleAtMinimumSize(named: "editor-min-dark")
    }

    /// Restart the app with an explicit appearance (the host may be in either mode).
    private func relaunch(interfaceStyle: String) {
        app.terminate()
        app = XCUIApplication()
        isolateStorage(for: app)
        app.launchArguments = ["-uitest-reset", "-uitest-skip-onboarding", "-ApplePersistenceIgnoreState", "YES",
                               "-AppleInterfaceStyle", interfaceStyle]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10), "Main window should exist")
    }

    private func assertFooterVisibleAtMinimumSize(named name: String) throws {
        // Drag the window's bottom-right corner down to the 1000x650 minimum.
        let win = app.windows.firstMatch
        let f = win.frame
        let origin = win.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: f.width - 2, dy: f.height - 2))
            .click(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: 998, dy: 648)))
        Thread.sleep(forTimeInterval: 0.8)

        XCTAssertTrue(openAddActionEditor(), "Editor sheet should open")
        Thread.sleep(forTimeInterval: 0.6)
        let window = app.windows.firstMatch.frame
        let cancel = app.buttons["Cancel"].firstMatch
        let addBtn = app.buttons["Add"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 3) && addBtn.exists, "Footer buttons should exist")
        XCTAssertTrue(window.contains(cancel.frame), "Cancel \(cancel.frame) must lie inside the window \(window)")
        XCTAssertTrue(window.contains(addBtn.frame), "Add \(addBtn.frame) must lie inside the window \(window)")
        XCTAssertTrue(cancel.isHittable, "Cancel must be clickable")

        let att = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
        // Also drop a PNG next to the tour output so it can be inspected.
        var home = NSHomeDirectory()
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { home = String(cString: dir) }
        let outDir = URL(fileURLWithPath: home).appendingPathComponent("mnt/macos-autoclicker-build/qa/editor-a")
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        try? app.windows.firstMatch.screenshot().pngRepresentation
            .write(to: outDir.appendingPathComponent("\(name).png"))
    }

    // MARK: - Driving helpers

    /// Type into the recognition OCR text field.
    @discardableResult
    private func typeIntoOCRField(_ text: String) -> Bool {
        let field = app.textFields["ocrTextField"].firstMatch
        guard field.waitForExistence(timeout: 3) else { return false }
        return focusAndType(text, into: field)
    }

    /// Click a field until it holds keyboard focus (focus can be stolen by other
    /// desktop activity), then type. Returns false if focus never arrived.
    @discardableResult
    private func focusAndType(_ text: String, into field: XCUIElement) -> Bool {
        for _ in 0..<4 {
            app.activate()
            field.click()
            Thread.sleep(forTimeInterval: 0.3)
            if (field.value(forKey: "hasKeyboardFocus") as? Bool) == true {
                field.typeText(text)
                return true
            }
        }
        return false
    }

    /// Open the Add Action editor via the toolbar/sidebar control and wait for
    /// the sheet's Trigger section to appear.
    @discardableResult
    private func openAddActionEditor(iPhoneMirroring: Bool = true) -> Bool {
        // New projects start with an unchosen window target, which hides the
        // phone-only actions (U32). Pick iPhone Mirroring unless told not to.
        if iPhoneMirroring {
            var seg = app.radioButtons["iPhone Mirroring"].firstMatch
            if !seg.waitForExistence(timeout: 5) { seg = app.segmentedControls["targetPicker"].buttons["iPhone Mirroring"] }
            if seg.waitForExistence(timeout: 2) { seg.click() }
        }
        let addBtn = app.buttons["addActionButton"].firstMatch
        guard addBtn.waitForExistence(timeout: 10) else { return false }
        addBtn.click()
        return app.staticTexts["Trigger"].waitForExistence(timeout: 5)
    }

    /// Drive a SwiftUI Picker rendered as a macOS popup button: open it, then
    /// pick the option whose visible title matches `option`.
    @discardableResult
    private func choose(picker label: String, option title: String) -> Bool {
        // Recent macOS releases no longer expose a SwiftUI Picker's label as the
        // popup's title, so look pickers up by accessibility identifier first.
        let ids = ["Action": "actionTypePicker", "Type": "triggerTypePicker"]
        let methodID = app.popUpButtons["closeMethodPicker"].exists ? "closeMethodPicker" : "openMethodPicker"
        let id = label == "Method" ? methodID : (ids[label] ?? label)
        var popUp = app.popUpButtons[id].firstMatch
        if !popUp.waitForExistence(timeout: 5) { popUp = app.popUpButtons[label].firstMatch }
        guard popUp.waitForExistence(timeout: 1) else { return false }
        popUp.click()
        let item = app.menuItems[title]
        guard item.waitForExistence(timeout: 5) else { return false }
        item.click()
        return true
    }

    /// Tap the primary footer button that stores a new action ("Add").
    @discardableResult
    private func tapAdd() -> Bool {
        let add = app.buttons["Add"].firstMatch
        guard add.waitForExistence(timeout: 3) else { return false }
        add.click()
        return true
    }

    /// Look up an element by accessibility identifier across any element type.
    /// Used for ids that may surface on different controls depending on how the
    /// SwiftUI view is bridged to AppKit (popUpButton vs. other).
    private func anyElement(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// The "Scrolls 5 lines per repeat …" caption. Matched by prefix to avoid
    /// depending on the em-dash glyph in the assertion string.
    private func scrollLinesCaption() -> XCUIElement {
        anyElement("scrollLinesCaption")
    }

    /// The phone-only warning Label. Matched by substring since SwiftUI Labels
    /// may collapse icon + text into a single staticText.
    private func phoneOnlyWarning() -> XCUIElement {
        anyElement("phoneOnlyWarning")
    }
}

// MARK: - Element wait helpers (file-local)

private extension XCUIElement {
    /// Inverse of waitForExistence: blocks up to `timeout` seconds for the
    /// element to disappear. Returns true once it is gone.
    @discardableResult
    func waitForNonExistence(timeout: TimeInterval) -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if !exists { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return !exists
    }
}
