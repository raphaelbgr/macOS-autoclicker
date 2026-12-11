import XCTest
import AppKit

/// Visual QA tour: walks every reachable screen and saves full-resolution PNGs
/// (`NN-<slug>-light.png` / `NN-<slug>-dark.png`). Never presses Start.
/// The runner is sandboxed, so every PNG is also kept as an XCTAttachment and
/// exported from the .xcresult afterwards.
final class ScreenshotTourTests: XCTestCase {

    private var app: XCUIApplication!
    private var suffix = "light"
    private var outDir: URL!
    private var seen: [String] = []

    override func setUpWithError() throws {
        continueAfterFailure = true
    }

    func testTourLight() throws { try runTour(dark: false) }
    func testTourDark() throws { try runTour(dark: true) }

    // MARK: - Launch

    /// `-ApplePersistenceIgnoreState YES` MUST stay the first pair (an odd number of
    /// -uitest-* flags before it swallows it and no window appears).
    private func launch(_ flags: [String], dark: Bool) {
        var args = ["-ApplePersistenceIgnoreState", "YES"] + flags
        // The desktop runs in Dark mode and AppleInterfaceStyle cannot be unset by
        // argument, so light mode opts the app into Aqua (always-light) instead.
        if dark { args += ["-AppleInterfaceStyle", "Dark"] }
        else { args += ["-NSRequiresAquaSystemAppearance", "YES"] }
        app.launchArguments = args
        app.launch()
        app.activate()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 20))
        pause(1)
    }

    // MARK: - Tour

    private func runTour(dark: Bool) throws {
        suffix = dark ? "dark" : "light"
        outDir = Self.outputDirectory()
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        print("TOUR_DIR \(outDir.path) mode=\(suffix)")

        app = XCUIApplication()
        isolateStorage(for: app)

        // ===== Launch 1: onboarding, fresh project, target picker, editor =====
        launch(["-uitest-onboarding-test", "-uitest-skip-onboarding"], dark: dark)

        // 01 onboarding
        let skip = app.buttons["onboardingSkipButton"]
        if skip.waitForExistence(timeout: 15) {
            pause(1)
            shot("01-onboarding-permissions")
            skip.click()
            _ = skip.waitForNonExistence(timeout: 5)
        } else { note("onboarding sheet missing") }

        _ = any("sidebarProjectRow").waitForExistence(timeout: 10)
        pause(1)
        shot("02-main-default-window-not-chosen")

        resizeWindow(toWidth: 300, height: 300)
        pause(1)
        shot("03-main-min-size")
        resizeWindow(toWidth: 1600, height: 1000)
        pause(1)
        shot("04-main-large")
        resizeWindow(toWidth: 1280, height: 800)

        // 05-08 target picker
        selectTarget("iPhone Mirroring", slug: "05-target-iphone-mirroring")
        selectTarget("Window", slug: "06-target-window-not-chosen")
        selectTarget("Region", slug: "07-target-region")
        selectTarget("Full Screen", slug: "08-target-full-screen")

        // 09 Project Options popover
        selectTarget("Window", slug: nil)
        let opts = any("projectOptionsButton")
        if opts.waitForExistence(timeout: 5) {
            opts.click(); pause(1)
            shotPopover("09-project-options-popover")
            for id in ["stopAfterFiresToggle", "stopAfterSecondsToggle"] {
                let t = any(id)
                if t.exists { t.click(); pause(0.4) }
            }
            pause(0.6)
            shotPopover("09b-project-options-stop-limits-on")
            app.typeKey(.escape, modifierFlags: [])
            pause(0.6)
        } else { note("projectOptionsButton missing") }

        // 10 editor, default (Add disabled, reason visible)
        if openEditor() {
            shot("10-editor-default-add-disabled")
            sheetScroll(-2000)
            shot("10b-editor-default-scrolled-footer")
            sheetScroll(2000)

            // 10c ready: OCR text + click position typed
            enter(any("ocrTextField"), "Game Over")
            enterPosition(x: "120", y: "80")
            pause(0.5)
            sheetScroll(2000)
            shot("10c-editor-ready-text-and-position")
            sheetScroll(-2000)
            shot("10d-editor-ready-footer-add-enabled")
            sheetScroll(2000)

            // gestures (Add not pressed)
            if choose("actionTypePicker", "Drag") { shot("11-editor-drag") }
            if choose("actionTypePicker", "Long press") { shot("12-editor-long-press") }
            if choose("actionTypePicker", "Scroll up") { shot("13-editor-scroll") }
            if choose("actionTypePicker", "Click") { }

            // triggers
            if choose("triggerTypePicker", "Repeatedly, every…") {
                shot("16-editor-trigger-interval")
                sheetScroll(-2000)
                shot("16b-editor-trigger-interval-footer")
                sheetScroll(2000)
            }
            if choose("triggerTypePicker", "When screen matches") {
                let tog = any("customCooldownToggle")
                if tog.waitForExistence(timeout: 3) {
                    tog.click(); pause(0.6)
                    shot("16c-editor-custom-wait-on")
                } else { note("customCooldownToggle missing") }
            }
            cancelEditor()
        } else { note("editor did not open") }

        // Open / Close app only exist with the iPhone Mirroring target
        selectTarget("iPhone Mirroring", slug: nil)
        if openEditor() {
            if choose("actionTypePicker", "Open app (for iPhone Mirroring)") {
                shot("14-editor-open-app-spotlight")
                if choose("openMethodPicker", "Tap icon (x, y)") { shot("14b-editor-open-app-tap-icon") }
            }
            if choose("actionTypePicker", "Close app (for iPhone Mirroring)") { shot("15-editor-close-app") }
            cancelEditor()
        } else { note("editor did not open (iphone)") }
        selectTarget("Window", slug: nil)

        // Seed one interval action so "After another action" has a sibling.
        if openEditor() {
            _ = choose("triggerTypePicker", "Repeatedly, every…")
            enterPosition(x: "200", y: "150")
            if tapAdd() {
                _ = app.staticTexts["Trigger"].waitForNonExistence(timeout: 5)
                pause(1)
                shot("17-main-one-action-added")
            } else { note("seed Add disabled"); cancelEditor() }
        }
        if openEditor() {
            if choose("triggerTypePicker", "After another action") {
                shot("17b-editor-trigger-after-another-action")
            }
            cancelEditor()
        }

        // ===== Launch 2: seeded timeline, sidebar, menus, settings =====
        app.terminate()
        pause(1)
        launch(["-uitest-reset", "-uitest-skip-onboarding", "-uitest-seed-timeline", "-uitest-tour"], dark: dark)
        _ = any("sidebarProjectRow").waitForExistence(timeout: 10)
        pause(1)
        shot("20-main-seeded-timeline")
        let sortSwitch = any("sortByActivitySwitch")
        if sortSwitch.waitForExistence(timeout: 3) {
            sortSwitch.click(); pause(0.8); shot("20b-main-timeline-sorted-by-activity")
            sortSwitch.click(); pause(0.5)
        } else { note("sortByActivitySwitch missing") }
        let edit = app.buttons.matching(identifier: "editActionButton").firstMatch
        if edit.waitForExistence(timeout: 3) {
            edit.click(); pause(1)
            if app.staticTexts["Trigger"].waitForExistence(timeout: 5) {
                shot("20c-editor-edit-existing-action")
                sheetScroll(-2000)
                shot("20d-editor-edit-existing-footer")
                sheetScroll(2000)
            }
            cancelEditor()
        } else { note("editActionButton missing") }

        // Cmd-N from a populated timeline (regression test for the enabledBinding crash)
        sidebarSection()

        // Menus
        for name in ["File", "Automation", "Help"] {
            let item = app.menuBars.menuBarItems[name]
            if item.waitForExistence(timeout: 3) {
                item.click(); pause(0.8)
                shotScreen("22-menu-\(name.lowercased())")
                app.typeKey(.escape, modifierFlags: []); pause(0.4)
            } else { note("menu \(name) missing") }
        }

        // Settings (⌘,) — every tab
        app.activate()
        app.typeKey(",", modifierFlags: .command)
        pause(1.5)
        let settingsWin = app.windows.containing(NSPredicate(format: "title == 'Settings' OR title == 'General' OR title == 'Hotkey'")).firstMatch
        if settingsWin.waitForExistence(timeout: 5) {
            for (t, slug) in [("General", "23-settings-general"), ("Hotkey", "23b-settings-hotkey")] {
                let b = settingsWin.toolbars.buttons[t].firstMatch
                if b.exists { b.click() }
                else if settingsWin.tabs[t].exists { settingsWin.tabs[t].click() }
                else { note("settings tab \(t) not found") }
                pause(0.8)
                shot(slug, window: settingsWin)
            }
            settingsWin.typeKey("w", modifierFlags: .command)
            pause(0.6)
        } else { note("settings window never opened") }

        // About panel (standard panel from the app menu)
        app.activate()
        let appMenu = app.menuBars.menuBarItems.element(boundBy: 1)
        if appMenu.waitForExistence(timeout: 3) {
            appMenu.click(); pause(0.6)
            let about = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'About'")).firstMatch
            if about.waitForExistence(timeout: 3) {
                about.click(); pause(1.5)
                let panel = app.windows.matching(NSPredicate(format: "title != 'macOS OCR AutoClicker'")).firstMatch
                if panel.waitForExistence(timeout: 4) {
                    shot("24-about-panel", window: panel)
                    panel.typeKey("w", modifierFlags: .command)
                } else { note("about panel window not found") }
            } else { note("About menu item missing"); app.typeKey(.escape, modifierFlags: []) }
        }

        // Permission banner is only evaluated outside UI-test mode (MainWindow.refreshPermissionGate
        // returns early under -uitest*), so it cannot be reached by the tour.
        note("permission banner unreachable under UI-test mode")

        print("TOUR_NOTES \(suffix): \(seen.joined(separator: " | "))")
    }

    /// Sidebar: several projects, rename, delete. Runs while a populated timeline is shown, so
    /// Cmd-N here doubles as a regression test for the TimelineView.enabledBinding(at:) crash.
    private func sidebarSection() {
        app.activate()
        app.typeKey("n", modifierFlags: .command); pause(1)
        app.typeKey("n", modifierFlags: .command); pause(1)
        shot("21-sidebar-multiple-projects")
        let rows = any("sidebarProjectRow")
        let rowQuery = app.descendants(matching: .any).matching(identifier: "sidebarProjectRow")
        let last = rowQuery.element(boundBy: max(0, rowQuery.count - 1))
        if rowQuery.count > 1, last.exists {
            last.rightClick(); pause(0.8)
            shotScreen("21b-sidebar-context-menu")
            let ren = app.menuItems["Rename…"].firstMatch
            if ren.waitForExistence(timeout: 3) {
                ren.click(); pause(1)
                shot("21c-rename-sheet")
                let field = any("renameProjectField")
                if field.waitForExistence(timeout: 3) {
                    enter(field, "Seeded")
                    pause(0.6)
                    shot("21d-rename-name-conflict")
                    enter(field, "Renamed project")
                    pause(0.4)
                    let ok = any("renameProjectConfirm")
                    if ok.exists { ok.click() } else { app.typeKey(.return, modifierFlags: []) }
                    _ = field.waitForNonExistence(timeout: 5)
                    pause(0.8)
                    shot("21e-sidebar-after-rename")
                } else { note("renameProjectField missing"); app.typeKey(.escape, modifierFlags: []) }
            } else { note("Rename… menu item missing"); app.typeKey(.escape, modifierFlags: []) }

            let target = rowQuery.element(boundBy: max(0, rowQuery.count - 1))
            target.rightClick(); pause(0.8)
            let del = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH 'Delete'")).firstMatch
            if del.waitForExistence(timeout: 3) {
                del.click(); pause(1)
                shot("21f-delete-confirmation")
                let cancel = app.buttons["Cancel"].firstMatch
                if cancel.waitForExistence(timeout: 3) { cancel.click() } else { app.typeKey(.escape, modifierFlags: []) }
                pause(0.5)
            } else { note("Delete menu item missing"); app.typeKey(.escape, modifierFlags: []) }
        } else { note("not enough sidebar rows") }
        _ = rows

        // back to the first project so later steps use it
        let firstRow = app.descendants(matching: .any).matching(identifier: "sidebarProjectRow").element(boundBy: 0)
        if firstRow.exists { firstRow.click(); pause(0.8) }
    }

    // MARK: - Capture

    private func shot(_ slug: String, window: XCUIElement? = nil) {
        // Sheets/dialogs are separate surfaces: crop the screen to the window frame.
        if window == nil, app.sheets.count > 0 { shotScreen(slug); return }
        let w = window ?? app.windows.firstMatch
        save(w.screenshot().image, slug)
    }

    /// Screen capture cropped to the main window frame (shows menus/sheets/popovers in context).
    private func shotScreen(_ slug: String, extraRight: CGFloat = 0) {
        let f = app.windows.firstMatch.frame
        let img = XCUIScreen.main.screenshot().image
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { save(img, slug); return }
        let scale = CGFloat(cg.width) / (NSScreen.main?.frame.width ?? CGFloat(cg.width))
        let rect = CGRect(x: f.minX * scale, y: f.minY * scale, width: (f.width + extraRight) * scale, height: f.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        if let crop = cg.cropping(to: rect) {
            save(NSImage(cgImage: crop, size: NSSize(width: crop.width, height: crop.height)), slug)
        } else { save(img, slug) }
    }

    /// The popover alone (it can extend past the window edge, where the desktop would show through).
    private func shotPopover(_ slug: String) {
        let p = app.popovers.firstMatch
        if p.exists { save(p.screenshot().image, slug) }
        else { note("popover element not found for \(slug)"); shotScreen(slug) }
    }

    private func save(_ image: NSImage, _ slug: String) {
        let name = "\(slug)-\(suffix).png"
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { note("encode failed \(name)"); return }
        let att = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        att.name = name
        att.lifetime = .keepAlways
        add(att)
        do { try png.write(to: outDir.appendingPathComponent(name)) }
        catch { /* sandboxed runner: attachments are exported from the .xcresult instead */ }
        print("TOUR_SHOT \(name) \(rep.pixelsWide)x\(rep.pixelsHigh)")
    }

    private func note(_ s: String) { seen.append(s); print("TOUR_NOTE \(suffix): \(s)") }
    private func pause(_ s: TimeInterval) { Thread.sleep(forTimeInterval: s) }

    static func outputDirectory() -> URL {
        if let d = ProcessInfo.processInfo.environment["AC_TOUR_DIR"], !d.isEmpty {
            return URL(fileURLWithPath: d)
        }
        var home = NSHomeDirectory()
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { home = String(cString: dir) }
        return URL(fileURLWithPath: home).appendingPathComponent("mnt/macos-autoclicker-build/qa/tour-final")
    }

    // MARK: - Driving

    private func any(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func selectTarget(_ title: String, slug: String?) {
        let r = app.radioButtons[title]
        if r.waitForExistence(timeout: 5) {
            r.click(); pause(0.8)
            if let slug { shot(slug) }
        } else { note("target \(title) missing") }
    }

    private func resizeWindow(toWidth w: CGFloat, height h: CGFloat) {
        let win = app.windows.firstMatch
        let f = win.frame
        let origin = win.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: f.width - 2, dy: f.height - 2))
        let end = origin.withOffset(CGVector(dx: w - 2, dy: h - 2))
        start.click(forDuration: 0.1, thenDragTo: end)
        pause(0.8)
        print("TOUR_RESIZE target=\(w)x\(h) now=\(win.frame.width)x\(win.frame.height)")
    }

    private func openEditor() -> Bool {
        let b = app.buttons["addActionButton"].firstMatch
        guard b.waitForExistence(timeout: 10) else { return false }
        b.click()
        let ok = app.staticTexts["Trigger"].waitForExistence(timeout: 5)
        pause(0.6)
        return ok
    }

    private func cancelEditor() {
        let c = app.buttons["Cancel"].firstMatch
        if c.waitForExistence(timeout: 3) { c.click() } else { app.typeKey(.escape, modifierFlags: []) }
        _ = app.staticTexts["Trigger"].waitForNonExistence(timeout: 5)
        pause(0.4)
    }

    private func tapAdd() -> Bool {
        let a = app.buttons["Add"].firstMatch
        guard a.waitForExistence(timeout: 3), a.isEnabled else { return false }
        a.click()
        return true
    }

    private func sheetScroll(_ dy: CGFloat) {
        let s = app.sheets.firstMatch
        if s.exists { s.scroll(byDeltaX: 0, deltaY: dy); pause(0.5) }
    }

    private func enter(_ el: XCUIElement, _ text: String) {
        guard el.waitForExistence(timeout: 3) else { note("field missing for '\(text)'"); return }
        el.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText(text)
    }

    /// Types X, Tabs to Y, types Y, Tabs out so both values commit.
    private func enterPosition(x: String, y: String) {
        let fx = any("positionXField")
        guard fx.waitForExistence(timeout: 3) else { note("positionXField missing"); return }
        fx.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText(x)
        app.typeKey(.tab, modifierFlags: [])
        app.typeKey("a", modifierFlags: .command)
        app.typeText(y)
        app.typeKey(.tab, modifierFlags: [])
        pause(0.4)
    }

    private func choose(_ id: String, _ option: String) -> Bool {
        let p = app.popUpButtons[id].firstMatch
        guard p.waitForExistence(timeout: 5) else { note("picker \(id) missing"); return false }
        p.click()
        let item = app.menuItems[option].firstMatch
        guard item.waitForExistence(timeout: 5) else { note("option \(option) missing"); app.typeKey(.escape, modifierFlags: []); return false }
        item.click()
        pause(0.7)
        return true
    }
}

private extension XCUIElement {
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
