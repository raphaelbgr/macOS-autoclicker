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

    /// Help-window screenshots (`help-<topic>-<n>-<light|dark>.png`).
    func testHelpImagesLight() throws { try runHelpImages(dark: false) }
    func testHelpImagesDark() throws { try runHelpImages(dark: true) }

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
            enter(any("ocrTextField"), "Continue")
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

    // MARK: - Help screenshots

    private func waitUntil(timeout: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; pause(0.2) }
        return cond()
    }

    /// Rounded-corner radius (points) of the macOS 26 window, used to blank the
    /// corner pixels a screen crop would otherwise take from the desktop.
    private static let windowCorner: CGFloat = 26
    private static let sheetCorner: CGFloat = 26

    private func runHelpImages(dark: Bool) throws {
        suffix = dark ? "dark" : "light"
        outDir = Self.helpOutputDirectory()
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        app = XCUIApplication()
        isolateStorage(for: app)

        // ---- Permissions card (no demo project needed) ----
        launch(["-uitest-onboarding-test", "-uitest-skip-onboarding"], dark: dark)
        let skip = app.buttons["onboardingSkipButton"]
        if skip.waitForExistence(timeout: 15) {
            pause(1.5)
            print("HELP_ONBOARDING_TREE \(app.windows.firstMatch.debugDescription)")
            helpPermissionsCard()
        } else { note("onboarding card missing") }
        app.terminate()
        pause(1)

        // ---- Demo project ----
        launch(["-uitest-reset", "-uitest-skip-onboarding", "-uitest-seed", "demo", "-uitest-fake-picker", "YES", "-uitest-fake-picker-name", "Demo Desk — Demo Desk"], dark: dark)
        _ = any("sidebarProjectRow").waitForExistence(timeout: 10)
        pause(1.5)
        // The fake picker stands in for the system window picker: choose it so the target row shows "Watching: ...".
        let windowSeg = app.radioButtons["Window"]
        if windowSeg.waitForExistence(timeout: 5) { windowSeg.click(); pause(1) }
        let choose = any("chooseWindowButton")
        if choose.waitForExistence(timeout: 10) {
            choose.click()
            let status = any("pickStatus")
            _ = status.waitForExistence(timeout: 5)
            let ok = waitUntil { (((status.value as? String) ?? status.label)).contains("Watching") }
            if !ok { note("pickStatus never showed Watching") }
        } else { note("chooseWindowButton missing") }
        pause(1)
        let win = app.windows.firstMatch
        XCTAssertTrue(win.exists)
        let wf = win.frame
        let wImg = win.screenshot().image
        saveHelp(wImg, "help-overview-1", corner: Self.windowCorner)

        // Verification shots (not shipped): full window at 1280x800 and at the minimum size.
        saveHelp(wImg, "verify-1280x800", corner: Self.windowCorner)
        resizeWindow(toWidth: 300, height: 300)
        pause(1.2)
        saveHelp(app.windows.firstMatch.screenshot().image, "verify-min", corner: Self.windowCorner)
        resizeWindow(toWidth: 1280, height: 800)
        pause(1.2)

        // Header crop: project title down to the target detail row.
        let title = any("headerProjectTitle").frame
        let region = any("chooseWindowButton").frame
        let picker = any("targetPicker").frame
        if title.width > 0, region.width > 0 {
            let status = any("pickStatus").frame
            let right = max(picker.maxX, status.maxX)
            let rect = CGRect(x: title.minX - 12, y: title.minY - 10,
                              width: right - title.minX + 28, height: region.maxY - title.minY + 24)
            saveHelp(crop(wImg, windowFrame: wf, rect: rect), "help-target-1")
        } else { note("header elements missing") }

        // Body crop: action list + live preview + log.
        let list = any("timelineList").frame
        let log = any("clearLogButton").frame
        if list.width > 0 {
            // Window-relative, in points, for the 1280x800 window: from the "Sort by activity" row to the
            // window's right edge (keeps "Open Logs" whole) and above the bottom rounded corner.
            let rect = CGRect(x: wf.minX + 403, y: wf.minY + 180, width: 873, height: 592.5)
            saveHelp(crop(wImg, windowFrame: wf, rect: rect), "help-run-1")
        } else { note("timeline missing") }
        _ = log

        // Sidebar crop.
        let sidebar = any("projectList").frame
        if sidebar.width > 0 {
            let rect = CGRect(x: wf.minX + 4, y: wf.minY + 4, width: sidebar.maxX - wf.minX - 16, height: min(sidebar.height + 60, 260))
            saveHelp(crop(wImg, windowFrame: wf, rect: rect), "help-projects-1")
        } else { note("project list missing") }

        // Project options popover with both stop limits on.
        let opts = any("projectOptionsButton")
        if opts.waitForExistence(timeout: 5) {
            opts.click(); pause(1)
            for id in ["stopAfterFiresToggle", "stopAfterSecondsToggle"] {
                let t = any(id)
                if t.exists, (t.value as? NSNumber)?.intValue != 1 { t.click(); pause(0.4) }
            }
            pause(0.8)
            let pop = app.popovers.firstMatch
            if pop.exists { screenCropShot(pop.frame, "help-options-1", corner: 12) } else { note("popover missing") }
            app.typeKey(.escape, modifierFlags: []); pause(0.6)
        } else { note("projectOptionsButton missing") }

        // Editor sheets: action 1 (match), 4 (timer), 5 (after another).
        let edits = app.buttons.matching(identifier: "editActionButton")
        func openEdit(_ i: Int) -> Bool {
            let b = edits.element(boundBy: i)
            guard b.waitForExistence(timeout: 5) else { return false }
            b.click()
            let ok = app.staticTexts["Trigger"].waitForExistence(timeout: 5)
            pause(1.2)
            return ok
        }
        if openEdit(0) {
            defocus()
            sheetShot("help-editor-1")
            cancelEditor()
        } else { note("editor 1 did not open") }
        if openEdit(3) { defocus(); sheetShot("help-trigger-1"); cancelEditor() } else { note("editor 4 did not open") }
        if openEdit(4) { defocus(); sheetShot("help-trigger-2"); cancelEditor() } else { note("editor 5 did not open") }
        print("HELP_NOTES \(suffix): \(seen.joined(separator: " | "))")
    }

    /// The permission rows of the onboarding card, without the app path.
    private func helpPermissionsCard() {
        let win = app.windows.firstMatch
        let wf = win.frame
        let wImg = win.screenshot().image
        // Crop to the title and the permission rows; the bundle path below stays out of the image.
        let title = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'One permission'")).firstMatch
        let granted = app.staticTexts.matching(NSPredicate(format: "value == 'Granted' OR value == 'Not granted'"))
        guard title.exists, granted.count >= 1 else { note("onboarding rows not found"); return }
        let rowsBottom = granted.element(boundBy: granted.count - 1).frame.maxY
        let rect = CGRect(x: title.frame.midX - 216, y: title.frame.minY - 8,
                          width: 432, height: rowsBottom - title.frame.minY + 40)
        saveHelp(crop(wImg, windowFrame: wf, rect: rect), "help-permissions-1")
    }

    /// Moves keyboard focus off the Name field so no text is shown selected.
    private func defocus() {
        let t = app.sheets.firstMatch.staticTexts["Trigger"].firstMatch
        if t.exists { t.click(); pause(0.4) }
    }

    /// A screen region (points), cropped from a full-screen capture; used for popovers.
    private func screenCropShot(_ f: CGRect, _ name: String, corner: CGFloat) {
        guard let cg = XCUIScreen.main.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let scale = CGFloat(cg.width) / (NSScreen.main?.frame.width ?? CGFloat(cg.width))
        let rect = CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        if let c = cg.cropping(to: rect) {
            saveHelp(NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height)), name, corner: corner, scale: scale)
        }
    }

    /// The open editor sheet only, taken from the screen so the sheet is included.
    private func sheetShot(_ name: String) {
        let sheet = app.sheets.firstMatch
        guard sheet.exists else { note("sheet missing for \(name)"); return }
        let f = sheet.frame.insetBy(dx: 0, dy: 1).offsetBy(dx: 0, dy: 1)
        guard let cg = XCUIScreen.main.screenshot().image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let scale = CGFloat(cg.width) / (NSScreen.main?.frame.width ?? CGFloat(cg.width))
        let rect = CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        if let c = cg.cropping(to: rect) {
            saveHelp(NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height)), name, corner: Self.sheetCorner * scale / scale, scale: scale)
        }
    }

    /// Crops `image` (a window screenshot) to `rect` given in screen points.
    private func crop(_ image: NSImage, windowFrame wf: CGRect, rect: CGRect) -> NSImage {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return image }
        let scale = CGFloat(cg.width) / wf.width
        let r = CGRect(x: (rect.minX - wf.minX) * scale, y: (rect.minY - wf.minY) * scale,
                       width: rect.width * scale, height: rect.height * scale)
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let c = cg.cropping(to: r) else { return image }
        return NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height))
    }

    /// Saves one help image: corners blanked (optional), downscaled to at most 1400 px wide.
    private func saveHelp(_ image: NSImage, _ name: String, corner: CGFloat = 0, scale: CGFloat = 0) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { note("no cgimage \(name)"); return }
        let pxScale = scale > 0 ? scale : CGFloat(cg.width) / max(image.size.width, 1)
        let w = cg.width, h = cg.height
        let outW = min(w, 1400), outH = Int((Double(h) * Double(outW) / Double(w)).rounded())
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .high
        if corner > 0 {
            let r = corner * pxScale * CGFloat(outW) / CGFloat(w)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: outW, height: outH), cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.clip()
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        guard let out = ctx.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: out)
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        let file = "\(name)-\(suffix).png"
        let att = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        att.name = file
        att.lifetime = .keepAlways
        add(att)
        try? png.write(to: outDir.appendingPathComponent(file))
        print("HELP_SHOT \(file) \(outW)x\(outH)")
    }

    static func helpOutputDirectory() -> URL {
        if let d = ProcessInfo.processInfo.environment["AC_HELP_DIR"], !d.isEmpty { return URL(fileURLWithPath: d) }
        var home = NSHomeDirectory()
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { home = String(cString: dir) }
        return URL(fileURLWithPath: home).appendingPathComponent("mnt/macos-autoclicker-build/qa/help-shots")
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


/// App Review test path, driven against a built store app (set `TEST_RUNNER_AC_REVIEW_APP` to the
/// .app path when calling xcodebuild). It follows the review notes: Calculator beside the app,
/// target Window -> Calculator, Add Action -> Capture -> click the 7 key -> Add -> Start -> Stop.
/// It does not touch system permission prompts; if one appears the run stops with a screenshot.
final class ReviewPathTests: XCTestCase {
    private var app: XCUIApplication!
    private var calc: XCUIApplication!
    private let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()

    private func say(_ s: String) { print("REVIEW \(stamp.string(from: Date())) \(s)") }
    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    private func pause(_ s: TimeInterval) { Thread.sleep(forTimeInterval: s) }

    private func calcDisplay() -> String {
        let all = calc.staticTexts.allElementsBoundByIndex
        for e in all where e.label == "Edit field" {
            let v = (e.value as? String) ?? e.label
            if !v.isEmpty, v.allSatisfy({ "0123456789,.-\u{200E}\u{2212} ".contains($0) }) { return v }
        }
        return "?"
    }

    private func logLines() -> [String] {
        app.staticTexts.allElementsBoundByIndex.compactMap { e -> String? in
            let v = (e.value as? String) ?? e.label
            return (v.contains("[CLICK]") || v.contains("Fired") || v.contains("kipped") || v.contains("Started") || v.contains("Stopped") || v.contains("covered") || v.contains("[")) ? v : nil
        }
    }

    func testReviewerPathEndToEnd() throws {
        guard let path = ProcessInfo.processInfo.environment["AC_REVIEW_APP"] else { throw XCTSkip("AC_REVIEW_APP not set") }
        // Calculator first, then the app under test.
        calc = XCUIApplication(bundleIdentifier: "com.apple.calculator")
        calc.launch()
        XCTAssertTrue(calc.windows.firstMatch.waitForExistence(timeout: 10), "Calculator window")
        // An external helper places Calculator (mtool place pid x y); wait until it has moved.
        say("PLACE_NOW frame=\(calc.windows.firstMatch.frame)")
        for _ in 0..<120 where calc.windows.firstMatch.frame.minX < 1600 { pause(0.5) }
        say("calculator placed frame=\(calc.windows.firstMatch.frame)")
        let ac = calc.buttons.matching(NSPredicate(format: "label IN {'AC','All Clear','Clear','C'} OR identifier IN {'AllClear','Clear'}")).firstMatch
        say("calculator clearButton exists=\(ac.exists) label=\(ac.label) all=\(calc.buttons.allElementsBoundByIndex.map { $0.label })")
        if ac.exists { ac.click(); pause(0.5) }
        say("calculator display after AC=\(calcDisplay())")
        app = XCUIApplication(url: URL(fileURLWithPath: path))
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-uitest", "-uitest-reset"]
        let id = UUID().uuidString
        app.launchEnvironment[AppPersistence.testIDEnvironmentKey] = id
        // The store app is sandboxed: its isolated storage must sit inside its own container.
        app.launchEnvironment[AppPersistence.testTemporaryDirectoryEnvironmentKey] = ProcessInfo.processInfo.environment["AC_REVIEW_TMP"] ?? FileManager.default.temporaryDirectory.path
        app.launch()
        say("launched app=\(path)")
        pause(2)
        shot("01-launch")

        // Step 1: first-run guide.
        let cont = any("onboardingDoneButton")
        let guide = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH 'One permission' OR label BEGINSWITH 'One permission'")).firstMatch
        say("step1 guideVisible=\(guide.waitForExistence(timeout: 8)) continueButton=\(cont.exists) quitReopen=\(any("onboardingQuitReopenButton").exists) bundlePath=\(any("onboardingBundlePath").exists)")
        let grants = app.staticTexts.matching(NSPredicate(format: "value == 'Granted' OR value == 'Not granted' OR label == 'Granted'")).allElementsBoundByIndex.map { ($0.value as? String) ?? $0.label }
        say("step1 permissionRows=\(grants)")
        shot("02-guide")
        if cont.exists { cont.click() } else if any("onboardingSkipButton").exists { any("onboardingSkipButton").click() }
        pause(1)

        // Step 2: Calculator was moved beside the app window before launch.
        let mainWin = app.windows.firstMatch
        let cw = calc.windows.firstMatch
        say("step2 appWindow=\(mainWin.frame) calcWindow=\(cw.frame) overlap=\(cw.frame.intersects(mainWin.frame))")

        // Step 3: Window target -> Calculator.
        let picker = any("targetPicker")
        say("step3 pickerExists=\(picker.exists) segments=\(picker.radioButtons.allElementsBoundByIndex.map { $0.label })")
        picker.radioButtons["Window"].click()
        pause(1)
        // The system picker is a separate process that XCUITest cannot drive: press the button,
        // then an external helper clicks Calculator in the picker (PICK_NOW is the cue).
        any("chooseWindowButton").click()
        say("PICK_NOW")
        let status = any("pickStatus")
        for _ in 0..<120 where !(((status.value as? String) ?? status.label).contains("Calculator")) { pause(0.5) }
        say("step3 pickStatus=\((status.value as? String) ?? status.label)")
        XCTAssertTrue(((status.value as? String) ?? status.label).contains("Calculator"), "Calculator picked in the macOS picker")
        pause(1)
        shot("03-target")

        // Step 4: Add Action -> capture -> click 7 -> Add.
        let addBtn = any("addActionButton"); addBtn.click(); pause(1.2)
        let sheet = app.sheets.firstMatch
        say("step4 sheet=\(sheet.exists) buttons=\(sheet.buttons.allElementsBoundByIndex.map { $0.label })")
        let placeholder = any("capturePlaceholderButton")
        let capNow = sheet.buttons["Capture Now"]
        say("step4 placeholder=\(placeholder.exists) captureNow=\(capNow.exists)")
        shot("04-sheet-before-capture")
        if placeholder.exists { placeholder.click() } else if capNow.exists { capNow.click() }
        pause(3)
        shot("05-after-capture")
        if ProcessInfo.processInfo.environment["AC_REVIEW_STOP_AFTER_CAPTURE"] != nil {
            say("STOP_AFTER_CAPTURE: leaving the app, Calculator and any prompt as they are")
            return
        }
        say("step4 afterCapture buttons=\(sheet.buttons.allElementsBoundByIndex.map { $0.label }) images=\(sheet.images.allElementsBoundByIndex.map { "\($0.identifier)|\($0.label)|\($0.frame)" })")
        // Position the click on the 7 key, relative to the Calculator window.
        for l in calc.debugDescription.split(separator: "\n") where l.contains("StaticText") || l.contains("Group") && l.contains("isplay") { say("CALCTREE \(l)") }
        let seven = calc.buttons["7"].firstMatch
        let rel = CGVector(dx: (seven.frame.midX - cw.frame.minX) / cw.frame.width, dy: (seven.frame.midY - cw.frame.minY) / cw.frame.height)
        say("step4 sevenKey=\(seven.frame) rel=\(rel)")
        let pic = sheet.images.matching(NSPredicate(format: "label CONTAINS[c] 'screenshot' OR label CONTAINS[c] 'click' OR identifier CONTAINS 'position'")).firstMatch
        say("step4 pictureElement exists=\(pic.exists) frame=\(pic.frame)")
        // Scroll the sheet until the 7 key on the picture is inside the visible part of the sheet.
        for i in 0..<12 {
            let y = pic.frame.minY + rel.dy * pic.frame.height
            let visible = y > sheet.frame.minY + 80 && y < sheet.frame.maxY - 80
            say("step4 scrollCheck i=\(i) targetY=\(y) sheet=\(sheet.frame) pic=\(pic.frame) visible=\(visible)")
            if visible { break }
            sheet.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -300)
            pause(0.5)
        }
        shot("05b-scrolled")
        if pic.exists {
            pic.coordinate(withNormalizedOffset: rel).click()
            pause(1)
        }
        shot("06-after-7")
        let xField = any("positionXField")
        say("step4 positionX=\((xField.value as? String) ?? "?")")
        // The sheet has two buttons named Add; the confirm button is the lowest one.
        let adds = sheet.buttons.matching(NSPredicate(format: "label == 'Add'")).allElementsBoundByIndex.sorted { $0.frame.maxY > $1.frame.maxY }
        say("step4 addButtons frames=\(adds.map { "\($0.frame) enabled=\($0.isEnabled) hittable=\($0.isHittable)" })")
        for b in adds where app.sheets.firstMatch.exists && b.isEnabled && b.isHittable {
            b.click(); pause(2)
            say("step4 clickedAdd sheetStillOpen=\(app.sheets.firstMatch.exists)")
        }
        say("step4 sheetClosed=\(!app.sheets.firstMatch.exists) rows=\(app.staticTexts.matching(identifier: "sidebarProjectRow").count)")
        shot("06b-after-add")

        // Step 5: Start -> click 7 once -> No match -> clear Calculator -> click again -> Stop button -> global hotkey.
        let startStop = any("startStopButton")
        let pill = { (self.any("statusPill").value as? String) ?? "?" }
        say("step5 startButton label=\(startStop.label) pill=\(pill()) display=\(calcDisplay())")
        startStop.click()
        pause(4)
        say("step5 afterStart pill=\(pill()) startStopLabel=\(startStop.label) display=\(calcDisplay())")
        shot("07-midrun")
        // Clear Calculator by clicking its clear key (the window matches the picture again).
        let clear = calc.buttons.matching(NSPredicate(format: "label CONTAINS 'Clear'")).firstMatch
        say("step5 clearKey exists=\(clear.exists) label=\(clear.label)")
        clear.click()
        say("step5 clicked clear at display=\(calcDisplay())")
        for i in 0..<12 {
            pause(0.5)
            say("step5 afterClear i=\(i) pill=\(pill()) display=\(calcDisplay())")
            if calcDisplay().contains("7") && i > 0 { break }
        }
        shot("07b-after-clear")
        // Stop with the red button.
        app.activate(); pause(1)
        startStop.click(); pause(1.5)
        say("step5 afterStopButton label=\(startStop.label) pill=\(pill()) display=\(calcDisplay())")
        let d1 = calcDisplay(); pause(3)
        say("step5 stableAfterStopButton=\(calcDisplay() == d1) display=\(calcDisplay())")
        shot("08-after-stop-button")
        // Clear again, Start, then stop with the hotkey while Calculator is frontmost.
        clear.click(); pause(0.5)
        startStop.click(); pause(3)
        say("step5 secondRun label=\(startStop.label) pill=\(pill()) display=\(calcDisplay())")
        calc.activate(); pause(1)
        calc.typeKey("s", modifierFlags: [.control, .option, .command])
        pause(2)
        say("step5 afterHotkey(calcFrontmost) label=\(startStop.label) pill=\(pill()) display=\(calcDisplay())")
        let d2 = calcDisplay(); pause(3)
        say("step5 stableAfterHotkey=\(calcDisplay() == d2) display=\(calcDisplay())")
        shot("09-end")
        app.terminate()
        calc.terminate()
    }
}
