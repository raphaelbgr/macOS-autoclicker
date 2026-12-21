//
//  DemoSeed.swift
//  macOS AutoClicker
//
//  UI-test hook `-uitest-seed demo`: fills the isolated test store with a
//  realistic sample project so the Help screenshots show real-looking
//  thumbnails, texts and trigger types instead of an empty app. Only active
//  under `-uitest*` launch arguments, and only ever writes to the isolated
//  test storage.
//

import AppKit
import CoreGraphics

enum DemoSeed {
    static let projectName = "Daily routine"
    private static let otherProjects = ["Photo exporter", "Weekly report"]
    /// Size of every generated reference scene, in pixels. It matches the
    /// region the demo project watches, so click positions are in region pixels.
    private static let scene = CGSize(width: 640, height: 400)

    /// True for `-uitest-seed demo` (the flag and its value are one NSUserDefaults pair).
    static var isRequested: Bool {
        guard AppPersistence.current.isUITest else { return false }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-uitest-seed"), args.indices.contains(i + 1) else { return false }
        return args[i + 1] == "demo"
    }

    /// Writes the demo projects to disk. Call before the project list is loaded.
    static func install() {
        let project = Project(name: projectName)
        try? project.ensureExists()

        func shot(_ index: Int, _ draw: (CGRect) -> Void) -> String {
            let image = render(draw)
            return (try? project.saveActionScreenshot(index: index, image: image)) ?? ""
        }

        let refresh = shot(0, drawRefreshScreen)
        let notice = shot(1, drawNotice)
        let next = shot(2, drawExportFinished)
        let retry = shot(3, drawRetry)
        let done = shot(4, drawDone)

        let actions = [
            ClickAction(x: 320, y: 300, label: "Click Refresh", threshold: 0.85,
                        screenshotPath: refresh, matchTexts: "Refresh",
                        matchArea: MatchArea(x: 0.30, y: 0.64, width: 0.40, height: 0.22)),
            ClickAction(x: 540, y: 92, label: "Dismiss the pop-up", threshold: 0.8,
                        screenshotPath: notice, matchTexts: "Update available",
                        matchArea: MatchArea(x: 0.12, y: 0.12, width: 0.76, height: 0.46)),
            ClickAction(delayMs: 300, x: 320, y: 330, label: "Press Continue", threshold: 0.85,
                        screenshotPath: next, matchTexts: "Continue, Next"),
            ClickAction(x: 320, y: 200, label: "Every 2 s: click", repeatCount: 2,
                        screenshotPath: retry, triggerType: .interval, intervalMs: 2000),
            ClickAction(delayMs: 800, x: 480, y: 340, label: "Click Done",
                        screenshotPath: done, triggerType: .afterTrigger, afterIndex: 3),
        ]
        try? project.saveTimeline(Timeline(name: projectName, actions: actions))
        var settings = ProjectSettings()
        settings.target = .region(CGRect(x: 100, y: 100, width: scene.width, height: scene.height))
        settings.matchMethod = .ssim
        settings.stopAfterFires = 50
        try? project.saveSettings(settings)

        for name in otherProjects {
            let other = Project(name: name)
            try? other.ensureExists()
            try? other.saveTimeline(Timeline(name: name))
            try? other.saveSettings(ProjectSettings())
        }
    }

    /// Adds sample live-state (match scores and activity-log lines) after the
    /// project is open. The log lines use the engine's own wording.
    @MainActor static func decorate(_ state: AppState) {
        guard state.selectedProjectName == projectName else { return }
        state.similarities = [0: 0.93, 1: 0.31, 2: 0.52, 3: 0, 4: 0]
        let log = state.logger
        log.log("Started automation", category: .timelineStart)
        log.log("Fired: Click Refresh", category: .clickExecuted, details: "Match 93%")
        log.log("Fired: Press Continue", category: .clickExecuted, details: "OCR: Continue")
        log.log("No match — best 52% (needs 85%)", category: .screenMismatch)
        log.log("Stopped automation", category: .timelineStop)
        state.logEntries = log.entries
        state.status = "No match — best 52% (needs 85%)"
    }

    // MARK: - Drawing

    private static func render(_ draw: (CGRect) -> Void) -> NSImage {
        let w = Int(scene.width), h = Int(scene.height)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(CGRect(origin: .zero, size: scene))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: scene)
        image.addRepresentation(rep)
        return image
    }

    private static func gradient(_ r: CGRect, _ top: NSColor, _ bottom: NSColor) {
        NSGradient(starting: top, ending: bottom)?.draw(in: r, angle: -90)
    }

    private static func text(_ s: String, size: CGFloat, color: NSColor, center: CGPoint, bold: Bool = true) {
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .heavy : .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let sz = (s as NSString).size(withAttributes: attrs)
        (s as NSString).draw(at: CGPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2), withAttributes: attrs)
    }

    private static func button(_ title: String, center: CGPoint, size: CGSize, fill: NSColor, font: CGFloat = 30) {
        let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        let path = NSBezierPath(roundedRect: rect, xRadius: size.height / 2, yRadius: size.height / 2)
        fill.setFill(); path.fill()
        NSColor.white.withAlphaComponent(0.85).setStroke(); path.lineWidth = 3; path.stroke()
        text(title, size: font, color: .white, center: center)
    }

    /// The scene is drawn with a bottom-left origin; the on-screen y of a click
    /// point (top-left origin) is flipped here.
    private static func flip(_ y: CGFloat) -> CGFloat { scene.height - y }

    /// Shared look for the sample screens: a plain light window with a title and a message.
    private static func plainWindow(_ r: CGRect, title: String, message: String) {
        gradient(r, NSColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1), NSColor(srgbRed: 0.84, green: 0.86, blue: 0.90, alpha: 1))
        text(title, size: 42, color: NSColor(srgbRed: 0.12, green: 0.15, blue: 0.22, alpha: 1), center: CGPoint(x: 320, y: flip(120)))
        text(message, size: 20, color: NSColor(srgbRed: 0.30, green: 0.34, blue: 0.42, alpha: 1),
             center: CGPoint(x: 320, y: flip(185)), bold: false)
    }

    private static let blue = NSColor(srgbRed: 0.10, green: 0.40, blue: 0.85, alpha: 1)

    private static func drawRefreshScreen(_ r: CGRect) {
        plainWindow(r, title: "Weekly report", message: "The numbers on this page are out of date.")
        button("Refresh", center: CGPoint(x: 320, y: flip(300)), size: CGSize(width: 220, height: 64), fill: blue, font: 28)
    }

    private static func drawNotice(_ r: CGRect) {
        gradient(r, NSColor(srgbRed: 0.80, green: 0.82, blue: 0.86, alpha: 1), NSColor(srgbRed: 0.62, green: 0.65, blue: 0.72, alpha: 1))
        let card = CGRect(x: 90, y: flip(330), width: 460, height: 250)
        let path = NSBezierPath(roundedRect: card, xRadius: 18, yRadius: 18)
        NSColor.white.setFill(); path.fill()
        text("Update available", size: 36, color: NSColor(srgbRed: 0.12, green: 0.15, blue: 0.22, alpha: 1), center: CGPoint(x: 320, y: flip(165)))
        text("A new version is ready to install.", size: 20, color: NSColor.darkGray, center: CGPoint(x: 320, y: flip(225)), bold: false)
        // Close button: grey disc with a white X at the card's top-right corner.
        let c = CGPoint(x: 540, y: flip(92))
        NSColor(srgbRed: 0.45, green: 0.48, blue: 0.55, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: c.x - 24, y: c.y - 24, width: 48, height: 48)).fill()
        let x = NSBezierPath()
        x.move(to: CGPoint(x: c.x - 11, y: c.y - 11)); x.line(to: CGPoint(x: c.x + 11, y: c.y + 11))
        x.move(to: CGPoint(x: c.x - 11, y: c.y + 11)); x.line(to: CGPoint(x: c.x + 11, y: c.y - 11))
        x.lineWidth = 6; x.lineCapStyle = .round
        NSColor.white.setStroke(); x.stroke()
    }

    private static func drawExportFinished(_ r: CGRect) {
        plainWindow(r, title: "Export finished", message: "Your file is ready.")
        NSColor(srgbRed: 0.20, green: 0.62, blue: 0.38, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: 280, y: flip(260), width: 80, height: 80)).fill()
        let tick = NSBezierPath()
        tick.move(to: CGPoint(x: 301, y: flip(218))); tick.line(to: CGPoint(x: 316, y: flip(233)))
        tick.line(to: CGPoint(x: 341, y: flip(202)))
        tick.lineWidth = 8; tick.lineCapStyle = .round; tick.lineJoinStyle = .round
        NSColor.white.setStroke(); tick.stroke()
        button("Continue", center: CGPoint(x: 320, y: flip(330)), size: CGSize(width: 230, height: 60), fill: blue, font: 26)
    }

    private static func drawRetry(_ r: CGRect) {
        plainWindow(r, title: "Connection lost", message: "The page could not be loaded.")
        button("Retry", center: CGPoint(x: 320, y: flip(200)), size: CGSize(width: 170, height: 56),
               fill: NSColor(srgbRed: 0.35, green: 0.38, blue: 0.46, alpha: 1), font: 26)
    }

    private static func drawDone(_ r: CGRect) {
        plainWindow(r, title: "All files saved", message: "Nothing else to do here.")
        button("Done", center: CGPoint(x: 480, y: flip(340)), size: CGSize(width: 190, height: 56), fill: blue, font: 26)
    }
}
