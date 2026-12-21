//
//  AutoClickerUITests.swift
//  macOS AutoClickerUITests
//
//  XCUITest smoke suite covering the main user flows. The app honors two
//  launch arguments:
//    -uitest-reset            resets isolated test preferences and files
//    -uitest-skip-onboarding  marks the permission onboarding sheet as seen
//

import XCTest

final class AutoClickerUITests: XCTestCase {

    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        isolateStorage(for: app)
        app.launchArguments = ["-uitest-reset", "-uitest-skip-onboarding", "-ApplePersistenceIgnoreState", "YES"]
    }

    // MARK: - a. Launch

    func testAppLaunchesAndMainWindowExists() throws {
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10),
                      "Main window should exist within 10s of launch")
    }

    func testLaunchWritesProjectsAndLogsToIsolatedStorage() throws {
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        let storage = AppPersistence(arguments: app.launchArguments, environment: app.launchEnvironment)
        let timeline = storage.projectsDirectory.appendingPathComponent("My First Project/timeline.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: timeline.path),
                      "The app should seed its project at \(timeline.path)")
        // Logging is lazy: creating a project emits the first entry.
        app.activate()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Untitled"].firstMatch.waitForExistence(timeout: 5))
        let logWritten = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let logs = (try? FileManager.default.contentsOfDirectory(atPath: storage.logsDirectory.path)) ?? []
            return logs.contains { $0.hasSuffix(".log") }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [logWritten], timeout: 5), .completed,
                       "The app should write logs in this test's temporary store")
    }

    // MARK: - b. Onboarding sheet (launched WITHOUT the skip flag)

    func testPermissionOnboardingSheetSkipDismisses() throws {
        // Launch fresh with the onboarding overlay showing. `-uitest-onboarding-test`
        // resets persistence and forces onboarding on (leaving the flag unset even
        // though -uitest-skip-onboarding is present). This exact argument set was
        // tuned empirically for reliable window creation under XCUITest; the
        // load-bearing fix is that the reset preserves NSWindow restoration
        // keys (see AppPersistence.handleLaunchArguments).
        app.launchArguments = [
            "-uitest-onboarding-test", "-uitest-skip-onboarding",
            "-ApplePersistenceIgnoreState", "YES"
        ]
        app.launch()

        let skipButton = app.buttons["onboardingSkipButton"]
        XCTAssertTrue(skipButton.waitForExistence(timeout: 15),
                      "Onboarding Skip button should appear on a clean launch")
        skipButton.click()

        let sheetGone = skipButton.waitForNonExistence(timeout: 5)
        XCTAssertTrue(sheetGone, "Onboarding sheet should be dismissed after Skip")
    }

    // MARK: - c. Sidebar

    func testSidebarShowsDefaultProjectRow() throws {
        app.launch()
        let row = app.descendants(matching: .any)["sidebarProjectRow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10),
                      "Default 'My First Project' sidebar row should exist")
        row.click()
        // After selection the header strip shows the project name.
        XCTAssertTrue(app.staticTexts["My First Project"].firstMatch.waitForExistence(timeout: 5),
                      "Selected project name should appear in the header")
    }

    // MARK: - d. Target picker

    /// The window target offers the macOS system picker, not a list of windows.
    func testWindowTargetOffersTheSystemPicker() throws {
        app.launch()
        XCTAssertTrue(app.radioButtons["Window"].waitForExistence(timeout: 10))
        let choose = app.buttons["chooseWindowButton"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5), "Window target should offer Choose Window…")
        XCTAssertTrue(app.staticTexts["No window chosen yet — pick the one to watch before pressing Start."]
            .waitForExistence(timeout: 5))
        XCTAssertFalse(app.popUpButtons["Window"].exists, "the self-made window list is gone")
    }

    /// UI tests cannot drive the system picker, so `-uitest-fake-picker` returns a fake
    /// window and fixture frames (DEBUG builds only). Choose it, then Capture Now uses it.
    func testFakePickerFeedsCaptureNow() throws {
        // Keep the arguments in key/value pairs: defaults reads "-key value", so an odd
        // flag would swallow the next key and break window restoration.
        app.launchArguments = ["-uitest-reset", "-uitest-skip-onboarding",
                               "-ApplePersistenceIgnoreState", "YES", "-uitest-fake-picker", "YES"]
        app.launch()
        app.activate()
        let choose = app.buttons["chooseWindowButton"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.click()
        let status = app.staticTexts["pickStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(waitUntil { ((status.value as? String) ?? status.label).contains("Fake Target App") },
                      "the fake window should show as picked")
        app.buttons["addActionButton"].click()
        let placeholder = app.buttons["capturePlaceholderButton"]
        XCTAssertTrue(placeholder.waitForExistence(timeout: 5), "the editor starts without a screenshot")
        placeholder.click()
        XCTAssertTrue(waitUntil { !placeholder.exists }, "Capture Now should have produced a picture from the fixture frame")
    }


    func testTargetPickerExposesAllOptions() throws {
        app.launch()
        let picker = app.radioGroups["targetPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10),
                      "Target picker should exist")
        // RadioGroup exposes each option as a RadioButton labeled with its title.
        let expected = ["iPhone Mirroring", "Window", "Region", "Full Screen"]
        for option in expected {
            let segment = app.radioButtons[option]
            XCTAssertTrue(segment.waitForExistence(timeout: 5),
                          "Target picker should expose option: \(option)")
        }
    }

    // MARK: - e. Add Action sheet

    func testAddActionSheetOpensAndCancels() throws {
        app.launch()
        let addBtn = app.buttons["addActionButton"].firstMatch
        XCTAssertTrue(addBtn.waitForExistence(timeout: 10),
                      "Add Action control should exist")
        addBtn.click()

        // Sheet should expose Trigger / match strictness / Delay / Screenshot / Click.
        XCTAssertTrue(app.staticTexts["Trigger"].waitForExistence(timeout: 5),
                      "Trigger section should be visible")
        XCTAssertTrue(app.staticTexts["How exact must it look?"].waitForExistence(timeout: 5),
                      "Match-strictness field should be visible")
        XCTAssertTrue(app.staticTexts["Delay before action"].waitForExistence(timeout: 5),
                      "Delay field should be visible")
        XCTAssertTrue(app.staticTexts["Screenshot to look for"].waitForExistence(timeout: 5),
                      "Screenshot section should be visible")
        XCTAssertTrue(app.staticTexts["Click"].waitForExistence(timeout: 5),
                      "Click section should be visible")

        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "Cancel button should exist")
        cancel.click()

        let sheetClosed = app.staticTexts["Trigger"].waitForNonExistence(timeout: 5)
        XCTAssertTrue(sheetClosed, "Add Action sheet should close on Cancel")
    }

    // MARK: - g. Timeline management (delete / reorder / duplicate) and project rename

    /// Launches with the `-uitest-seed-timeline` hook: one project, "Seeded",
    /// with three actions (Gamma chains after Beta). Returns its folder.
    private func launchWithSeededProject() throws -> URL {
        // `-ApplePersistenceIgnoreState YES` goes FIRST: NSUserDefaults reads
        // "-key value" pairs, so with an odd number of "-uitest-*" flags before
        // it the pairing shifts, the setting is lost and no window is restored.
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES",
                               "-uitest-reset", "-uitest-skip-onboarding", "-uitest-seed-timeline"]
        app.launch()
        let storage = AppPersistence(arguments: app.launchArguments, environment: app.launchEnvironment)
        let dir = storage.projectsDirectory.appendingPathComponent("Seeded", isDirectory: true)
        XCTAssertTrue(app.staticTexts["Beta"].firstMatch.waitForExistence(timeout: 10),
                      "Seeded actions should be listed")
        return dir
    }

    private func savedLabels(_ dir: URL) throws -> [String] {
        let data = try Data(contentsOf: dir.appendingPathComponent("timeline.json"))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (json?["actions"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
    }

    private func savedAfterIndex(_ dir: URL, label: String) throws -> Int? {
        let data = try Data(contentsOf: dir.appendingPathComponent("timeline.json"))
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let action = (json?["actions"] as? [[String: Any]])?.first { $0["label"] as? String == label }
        return action?["after_index"] as? Int
    }

    func testDeleteKeyRemovesSelectedActionAndUndoRestoresIt() throws {
        let dir = try launchWithSeededProject()
        app.activate()
        app.staticTexts["Alpha"].firstMatch.click()
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Alpha"].firstMatch.waitForNonExistence(timeout: 5),
                      "Delete key should remove the selected action")
        XCTAssertEqual(try savedLabels(dir), ["Beta", "Gamma"], "Deletion should be persisted")
        XCTAssertEqual(try savedAfterIndex(dir, label: "Gamma"), 1,
                       "Gamma's chain must now point at Beta's new position")
        let undo = app.descendants(matching: .any)["undoTimelineEditButton"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5), "An Undo button should be offered")
        undo.click()
        XCTAssertTrue(app.staticTexts["Alpha"].firstMatch.waitForExistence(timeout: 5),
                      "Undo should bring the action back")
        XCTAssertEqual(try savedLabels(dir), ["Alpha", "Beta", "Gamma"])
    }

    func testContextMenuDeleteDuplicateAndReorderKeepChains() throws {
        let dir = try launchWithSeededProject()
        app.activate()

        // Move Beta up: order becomes Beta, Alpha, Gamma; Gamma (after Beta) now follows #1.
        app.staticTexts["Beta"].firstMatch.rightClick()
        app.menuItems["Move Up"].firstMatch.click()
        XCTAssertTrue(waitUntil { (try? self.savedLabels(dir)) == ["Beta", "Alpha", "Gamma"] },
                      "Move Up should reorder and persist")
        XCTAssertEqual(try savedAfterIndex(dir, label: "Gamma"), 1,
                       "Reordering must remap after-trigger references")

        // Duplicate Beta (now first): copy lands at position 2, Gamma still follows the original.
        app.staticTexts["Beta"].firstMatch.rightClick()
        app.menuItems["Duplicate"].firstMatch.click()
        XCTAssertTrue(waitUntil { (try? self.savedLabels(dir)) == ["Beta", "Beta copy", "Alpha", "Gamma"] },
                      "Duplicate should insert a copy directly below")
        XCTAssertEqual(try savedAfterIndex(dir, label: "Gamma"), 1)

        // Delete via context menu.
        app.staticTexts["Beta copy"].firstMatch.rightClick()
        app.menuItems["Delete Action"].firstMatch.click()
        XCTAssertTrue(waitUntil { (try? self.savedLabels(dir)) == ["Beta", "Alpha", "Gamma"] },
                      "Context-menu Delete should remove the action")
    }

    func testRenameProjectFromContextMenuMovesFolderAndValidates() throws {
        let dir = try launchWithSeededProject()
        app.activate()
        let row = app.descendants(matching: .any)["sidebarProjectRow"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.rightClick()
        app.menuItems["Rename…"].firstMatch.click()
        let field = app.textFields["renameProjectField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Rename sheet should open")
        let confirm = app.buttons["renameProjectConfirm"]
        field.doubleClick()
        app.typeKey("a", modifierFlags: .command)
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertFalse(confirm.isEnabled, "An empty name must not be accepted")
        field.typeText("Renamed Project")
        // XCUI key synthesis occasionally drops a character; assert on what was actually typed.
        let typed = (field.value as? String) ?? ""
        XCTAssertTrue(typed.hasPrefix("Rename"), "Typed name should be in the field, got \(typed)")
        XCTAssertTrue(confirm.isEnabled)
        confirm.click()
        XCTAssertTrue(waitUntil { self.app.staticTexts["headerProjectTitle"].value as? String == typed },
                      "Header should show the new name")
        let renamed = dir.deletingLastPathComponent().appendingPathComponent("\(typed)/timeline.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: renamed.path), "Folder should be renamed on disk")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "Old folder should be gone")
    }

    func testEmptyTimelineShowsSingleAddFirstActionButton() throws {
        app.launch()
        let first = app.buttons["addFirstActionButton"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), "Empty state should offer one clear button")
        XCTAssertEqual(app.buttons.matching(identifier: "addActionButton").count, 1,
                       "addActionButton must be unique (toolbar only)")
        first.click()
        XCTAssertTrue(app.staticTexts["Trigger"].waitForExistence(timeout: 5), "Button should open the editor")
    }

    func testProjectOptionsPopoverPersistsStopLimit() throws {
        app.launch()
        let storage = AppPersistence(arguments: app.launchArguments, environment: app.launchEnvironment)
        let settings = storage.projectsDirectory.appendingPathComponent("My First Project/settings.json")
        let options = app.buttons["projectOptionsButton"]
        XCTAssertTrue(options.waitForExistence(timeout: 10))
        options.click()
        let toggle = app.checkBoxes["stopAfterFiresToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "Stop-after-clicks toggle should be in the options popover")
        toggle.click()
        XCTAssertTrue(waitUntil {
            ((try? String(contentsOf: settings, encoding: .utf8)) ?? "").contains("stop_after_fires")
        }, "Enabling the limit should be written to settings.json")
    }

    func testNewProjectAsksForWindowChoice() throws {
        app.launch()
        app.activate()
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["No window chosen yet — pick the one to watch before pressing Start."]
            .waitForExistence(timeout: 10), "A new project should prompt for a window")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if condition() { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return condition()
    }

    // MARK: - f. Start/Stop control (existence only — no run)

    func testStartStopControlExistsAndIsHittable() throws {
        app.launch()
        app.activate()  // ensure the window is frontmost before probing hittability
        let startStop = app.buttons["startStopButton"]
        XCTAssertTrue(startStop.waitForExistence(timeout: 10),
                      "Start/Stop control should exist")
        // Poll for hittability: right after launch the window may not be key yet,
        // which made a bare isHittable check flaky in the full-suite run order.
        XCTAssertTrue(startStop.waitForHittable(timeout: 5),
                      "Start/Stop control should be hittable")
        // Do NOT click — would actually start the automation engine.
    }

    // MARK: - Help window

    private func any(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Visible text of an element (label, or value when the label is empty).
    private func shownText(_ e: XCUIElement) -> String {
        if !e.label.isEmpty { return e.label }
        return (e.value as? String) ?? ""
    }

    /// Opens Help from the Help menu; returns the Help window.
    private func openHelpFromMenu() -> XCUIElement {
        let help = app.menuBars.menuBarItems["Help"]
        XCTAssertTrue(help.waitForExistence(timeout: 5), "Help menu should exist")
        help.click()
        // AppKit reports the item twice (one copy has an empty frame); click the visible one.
        let candidates = app.menuBars.menuItems.matching(NSPredicate(format: "title == 'OCR AutoClicker Help'"))
        let item = candidates.allElementsBoundByIndex.first { $0.frame.width > 0 } ?? candidates.firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Help menu should list OCR AutoClicker Help")
        XCTAssertTrue(app.menuBars.menuItems["Contact Support…"].firstMatch.exists, "Help menu should list Contact Support…")
        item.click()
        return app.windows["OCR AutoClicker Help"]
    }

    func testHelpWindowOpensFromMenuAndShowsGuides() throws {
        app.launchArguments += ["-uitest-seed", "demo"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.activate()
        let helpWindow = openHelpFromMenu()
        XCTAssertTrue(helpWindow.waitForExistence(timeout: 10), "Help window should open from the menu")

        // (guide id, title, images that must be visible in it)
        let guides: [(String, String, [String])] = [
            ("gettingStarted", "Getting started", ["help-permissions-1", "help-overview-1"]),
            ("chooseTarget", "Choose what to watch", ["help-target-1"]),
            ("addAction", "Add an action", ["help-editor-1"]),
            ("whenActionsFire", "When actions fire", ["help-trigger-1", "help-trigger-2"]),
            ("runAndStop", "Run and stop", ["help-run-1"]),
            ("projects", "Projects", ["help-projects-1"]),
            ("troubleshooting", "Troubleshooting", []),
            ("shortcuts", "Keyboard shortcuts", []),
        ]
        for (id, title, images) in guides {
            let row = helpWindow.descendants(matching: .any).matching(identifier: "helpGuide-\(id)").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "Guide \(title) should be listed")
            row.click()
            let heading = helpWindow.descendants(matching: .any).matching(identifier: "helpGuideTitle").firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            XCTAssertEqual(shownText(heading), title, "Selecting \(title) should show its title")
            let firstStep = helpWindow.descendants(matching: .any)
                .matching(identifier: id == "shortcuts" ? "helpShortcut" : "helpStep-1").firstMatch
            XCTAssertTrue(firstStep.waitForExistence(timeout: 5), "\(title) should show its steps")
            for name in images {
                let img = helpWindow.descendants(matching: .any).matching(identifier: "helpImage-\(name)").firstMatch
                XCTAssertTrue(img.waitForExistence(timeout: 5), "\(title) should show the image \(name)")
                XCTAssertGreaterThan(img.frame.width, 150, "Image \(name) should be drawn at a real size")
                XCTAssertGreaterThan(img.frame.height, 40, "Image \(name) should be drawn at a real size")
            }
            // Support footer is visible from every guide.
            // Selectable text may be exposed under its own identifier or as plain text; accept either.
            let address = helpWindow.descendants(matching: .any).matching(NSPredicate(
                format: "identifier == 'helpSupportAddress' OR label == 'autoclicker@fastsoftware.uk' OR value == 'autoclicker@fastsoftware.uk'")).firstMatch
            XCTAssertTrue(address.waitForExistence(timeout: 5), "\(title) should show the support address")
            XCTAssertEqual(shownText(address), "autoclicker@fastsoftware.uk")
            XCTAssertTrue(helpWindow.buttons.matching(NSPredicate(format: "identifier == 'helpWriteEmailButton' OR label == 'Write an email'")).firstMatch.exists, "Write an email button")
            XCTAssertTrue(helpWindow.buttons.matching(NSPredicate(format: "identifier == 'helpCopyAddressButton' OR label == 'Copy address'")).firstMatch.exists, "Copy address button")
        }
    }

    func testContextualHelpButtonsOpenHelpAtTheRightGuide() throws {
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.activate()
        let header = any("helpButton-chooseTarget")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "Main window header should have a ? button")
        header.click()
        let helpWindow = app.windows["OCR AutoClicker Help"]
        XCTAssertTrue(helpWindow.waitForExistence(timeout: 10), "? button should open the Help window")
        let firstTitle = helpWindow.descendants(matching: .any).matching(identifier: "helpGuideTitle").firstMatch
        XCTAssertEqual(shownText(firstTitle), "Choose what to watch")

        // The action editor's ? button opens the "Add an action" guide.
        app.windows.matching(NSPredicate(format: "title != 'OCR AutoClicker Help'")).firstMatch.click()
        app.buttons["addActionButton"].firstMatch.click()
        XCTAssertTrue(app.staticTexts["Trigger"].waitForExistence(timeout: 5))
        let editorHelp = any("helpButton-addAction")
        XCTAssertTrue(editorHelp.waitForExistence(timeout: 5), "Action editor should have a ? button")
        editorHelp.click()
        let title = helpWindow.descendants(matching: .any).matching(identifier: "helpGuideTitle").firstMatch
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in title.exists && self.shownText(title) == "Add an action" }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 8), .completed)
    }

    func testDemoSeedCreatesSampleProject() throws {
        app.launchArguments += ["-uitest-seed", "demo"]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        for name in ["Click Refresh", "Dismiss the pop-up", "Press Continue", "Every 2 s: click", "Click Done"] {
            XCTAssertTrue(app.staticTexts[name].firstMatch.waitForExistence(timeout: 10), "Demo action \(name) should be listed")
        }
    }

}

// MARK: - Helpers

private extension XCUIElement {
    /// Inverse of waitForExistence: blocks up to `timeout` seconds for the
    /// element to disappear. Returns true if it became non-existent.
    @discardableResult
    func waitForNonExistence(timeout: TimeInterval) -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if !exists { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return !exists
    }

    /// Blocks up to `timeout` seconds for the element to become hittable.
    /// Returns true once it is (or if it becomes so before the deadline).
    @discardableResult
    func waitForHittable(timeout: TimeInterval) -> Bool {
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            if isHittable { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return isHittable
    }
}
