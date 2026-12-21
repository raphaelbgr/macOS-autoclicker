// DemoDesk.swift - a tiny original, plain productivity window used as the target for
// the product demo. One file, built with swiftc (see build.sh).
//
//   DemoDesk --log <file> [--timeout <sec>] [--x <px> --y <px>] [--work-secs 12]
//            [--popup-at 3.5,7.5] [--hold idle|working|popup|complete|done] [--count N]
//            [--snapshot out.png]   render the held state to a PNG and exit (no window on screen)
//
// Phases: idle (Refresh button) -> working (reports update, a "Download complete" pop-up
// appears and must be dismissed) -> complete ("Session expired - Continue") -> idle.
// Every mouse click is appended to the log file as: ms x y element phase count
// (x, y in window points, origin top-left). Exits by itself after --timeout seconds.

import AppKit

// MARK: - Arguments

struct Options {
    var logPath: String?
    var timeout: Double = 120
    var x: Double = 40, y: Double = 60
    var workSecs: Double = 12
    var popupAt: [Double] = [3.5, 7.5]
    var hold: String?
    var count: Int = 0
    var snapshot: String?
}

func parseOptions() -> Options {
    var o = Options()
    var it = CommandLine.arguments.dropFirst().makeIterator()
    while let a = it.next() {
        switch a {
        case "--log": o.logPath = it.next()
        case "--timeout": o.timeout = Double(it.next() ?? "") ?? o.timeout
        case "--x": o.x = Double(it.next() ?? "") ?? o.x
        case "--y": o.y = Double(it.next() ?? "") ?? o.y
        case "--work-secs": o.workSecs = Double(it.next() ?? "") ?? o.workSecs
        case "--popup-at": o.popupAt = (it.next() ?? "").split(separator: ",").compactMap { Double($0) }
        case "--hold": o.hold = it.next()
        case "--count": o.count = Int(it.next() ?? "") ?? 0
        case "--snapshot": o.snapshot = it.next()
        default: break
        }
    }
    return o
}

// MARK: - Desk view

enum Phase: String { case idle, working, complete }

final class DeskView: NSView {
    static let size = NSSize(width: 560, height: 740)

    // Hit rects, window points, top-left origin (this view is flipped).
    let refreshRect = NSRect(x: 140, y: 330, width: 280, height: 120)
    let syncRect = NSRect(x: 400, y: 560, width: 90, height: 90)
    let doneRect = NSRect(x: 70, y: 150, width: 90, height: 90)
    let cardRect = NSRect(x: 50, y: 230, width: 460, height: 300)
    let dismissRect = NSRect(x: 150, y: 430, width: 260, height: 70)
    let continueRect = NSRect(x: 140, y: 440, width: 280, height: 80)

    var opts: Options
    var phase: Phase = .idle
    var popup = false
    var popupClosesAt: Double = 0   // >0 while the Dismiss button shows pressed, before the pop-up closes
    var doneUntil: Double = 0
    var count = 0
    var workStart: Double = 0
    var nextPopup = 0
    var lastTick: Double = 0
    var logHandle: FileHandle?
    var frozen = false
    let t0 = ProcessInfo.processInfo.systemUptime

    init(opts: Options) {
        self.opts = opts
        super.init(frame: NSRect(origin: .zero, size: DeskView.size))
        if let p = opts.logPath {
            FileManager.default.createFile(atPath: p, contents: Data("ms\tx\ty\telement\tphase\tcount\n".utf8))
            logHandle = FileHandle(forWritingAtPath: p)
            logHandle?.seekToEndOfFile()
        }
        count = opts.count
        if let h = opts.hold {
            frozen = true
            switch h {
            case "working": phase = .working
            case "popup": phase = .working; popup = true
            case "done": phase = .working; doneUntil = 1e9
            case "complete": phase = .complete
            default: phase = .idle
            }
        }
        Timer.scheduledTimer(withTimeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in self?.tick() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func now() -> Double { ProcessInfo.processInfo.systemUptime - t0 }

    func log(_ s: String) {
        logHandle?.write(Data((s + "\n").utf8))
    }

    func setPhase(_ p: Phase) {
        phase = p
        popup = false; popupClosesAt = 0
        if p == .working { workStart = now(); nextPopup = 0; lastTick = now() }
        log("\(Int(now() * 1000))\t-\t-\tEVENT:phase_\(p.rawValue)\t\(p.rawValue)\t\(count)")
        needsDisplay = true
    }

    func tick() {
        if frozen { return }
        if phase == .working {
            let t = now() - workStart
            if now() - lastTick >= 0.5 { count += 1; lastTick = now() }
            if !popup, nextPopup < opts.popupAt.count, t >= opts.popupAt[nextPopup] {
                nextPopup += 1
                popup = true
                log("\(Int(now() * 1000))\t-\t-\tEVENT:popup_shown\tworking\t\(count)")
            }
            if popup, popupClosesAt > 0, now() >= popupClosesAt {
                popup = false; popupClosesAt = 0; doneUntil = now() + 3
            }
            if t >= opts.workSecs { setPhase(.complete) }
            needsDisplay = true
        } else if doneUntil > now() {
            needsDisplay = true
        }
    }

    // MARK: Clicks

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        var element = "none"
        switch phase {
        case .idle:
            if refreshRect.contains(p) { element = "refresh"; setPhase(.working) }
        case .working:
            if popup {
                if popupClosesAt > 0 {
                    element = "closing"
                } else if dismissRect.contains(p) {
                    // Pressed state now; the pop-up closes ~400 ms later (see tick()).
                    element = "dismiss"; count += 10; popupClosesAt = now() + 0.4
                    needsDisplay = true
                } else if cardRect.contains(p) { element = "card" } else { element = "popup-backdrop" }
            } else if doneUntil > now(), doneRect.contains(p) {
                element = "done"; doneUntil = 0
            } else if syncRect.contains(p) {
                element = "sync"; count += 1
            }
        case .complete:
            if continueRect.contains(p) { element = "continue"; count = 0; setPhase(.idle) }
        }
        log("\(Int(now() * 1000))\t\(Int(p.x))\t\(Int(p.y))\t\(element)\t\(phase.rawValue)\t\(count)")
        needsDisplay = true
    }

    // MARK: Drawing

    func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: a)
    }

    func text(_ s: String, in r: NSRect, size: CGFloat, weight: NSFont.Weight = .bold,
              color: NSColor = .white, mono: Bool = false, align: NSTextAlignment = .center) {
        let para = NSMutableParagraphStyle(); para.alignment = align
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                        : NSFont.systemFont(ofSize: size, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
        let h = (s as NSString).size(withAttributes: attrs).height
        (s as NSString).draw(in: NSRect(x: r.minX, y: r.minY + (r.height - h) / 2, width: r.width, height: h),
                             withAttributes: attrs)
    }

    func card(_ r: NSRect, radius: CGFloat = 16) {
        let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.10)
        sh.shadowOffset = NSSize(width: 0, height: -2); sh.shadowBlurRadius = 8; sh.set()
        rgb(0xFFFFFF).setFill(); path.fill()
        NSGraphicsContext.restoreGraphicsState()
        rgb(0xD9DEE7).setStroke(); path.lineWidth = 1; path.stroke()
    }

    func button(_ r: NSRect, _ label: String, top: UInt32, bottom: UInt32, size: CGFloat) {
        let path = NSBezierPath(roundedRect: r, xRadius: 16, yRadius: 16)
        NSGradient(starting: rgb(top), ending: rgb(bottom))!.draw(in: path, angle: 90)
        rgb(0xFFFFFF, 0.25).setStroke(); path.lineWidth = 1; path.stroke()
        text(label, in: r, size: size, weight: .semibold)
    }

    override func draw(_ dirtyRect: NSRect) {
        let b = bounds
        rgb(0xF1F4F8).setFill(); b.fill()

        // Header
        rgb(0xFFFFFF).setFill(); NSRect(x: 0, y: 0, width: b.width, height: 96).fill()
        rgb(0xD9DEE7).setFill(); NSRect(x: 0, y: 96, width: b.width, height: 1).fill()
        NSAttributedString(string: "Demo Desk", attributes: [
            .font: NSFont.systemFont(ofSize: 26, weight: .bold), .foregroundColor: rgb(0x1F2937)]
        ).draw(at: NSPoint(x: 28, y: 20))
        NSAttributedString(string: "Weekly summary", attributes: [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: rgb(0x6B7280)]
        ).draw(at: NSPoint(x: 30, y: 58))
        NSAttributedString(string: "ITEMS", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: rgb(0x6B7280), .kern: 1.5]
        ).draw(at: NSPoint(x: b.width - 190, y: 20))
        text(String(count), in: NSRect(x: b.width - 200, y: 38, width: 172, height: 46), size: 38,
             weight: .semibold, color: rgb(0x1F2937), mono: true, align: .right)

        switch phase {
        case .idle:
            card(NSRect(x: 40, y: 130, width: 480, height: 170))
            text("Reports are up to date", in: NSRect(x: 40, y: 150, width: 480, height: 50), size: 28,
                 weight: .semibold, color: rgb(0x1F2937))
            text("Last refreshed at 09:41", in: NSRect(x: 40, y: 200, width: 480, height: 30), size: 17,
                 weight: .regular, color: rgb(0x6B7280))
            text("3 reports  |  0 pending", in: NSRect(x: 40, y: 240, width: 480, height: 30), size: 15,
                 weight: .medium, color: rgb(0x2563EB))
            button(refreshRect, "Refresh", top: 0x3B82F6, bottom: 0x2563EB, size: 44)
            text("Reports sync when you press Refresh", in: NSRect(x: 0, y: 490, width: b.width, height: 30), size: 16,
                 weight: .medium, color: rgb(0x6B7280))
        case .working:
            // status strip: icon (or the Done pill) at doneRect
            card(NSRect(x: 40, y: 130, width: 480, height: 122))
            if doneUntil > now() {
                let pill = NSRect(x: doneRect.minX, y: doneRect.midY - 24, width: doneRect.width, height: 48)
                rgb(0x16A34A).setFill(); NSBezierPath(roundedRect: pill, xRadius: 24, yRadius: 24).fill()
                text("Done", in: pill, size: 22, weight: .semibold)
            } else {
                rgb(0xDBEAFE).setFill(); NSBezierPath(ovalIn: doneRect.insetBy(dx: 12, dy: 12)).fill()
                text("\u{21BB}", in: doneRect.insetBy(dx: 12, dy: 12), size: 36, weight: .regular, color: rgb(0x2563EB))
            }
            text("Updating reports", in: NSRect(x: 190, y: 150, width: 320, height: 40), size: 24,
                 weight: .semibold, color: rgb(0x1F2937), align: .left)
            text("Please keep this window open", in: NSRect(x: 190, y: 190, width: 320, height: 30), size: 15,
                 weight: .regular, color: rgb(0x6B7280), align: .left)
            // report rows with moving progress bars
            let t = now()
            let names = ["Sales summary", "Inventory", "Expenses"]
            for i in 0..<3 {
                let r = NSRect(x: 40, y: 280 + CGFloat(i) * 90, width: 480, height: 74)
                card(r, radius: 14)
                text(names[i], in: NSRect(x: 60, y: r.minY + 8, width: 300, height: 30), size: 18,
                     weight: .semibold, color: rgb(0x1F2937), align: .left)
                text("Updating", in: NSRect(x: 380, y: r.minY + 8, width: 120, height: 30), size: 14,
                     weight: .medium, color: rgb(0x6B7280), align: .right)
                let phaseOff = Double(i) * 0.9
                let f = CGFloat(frozen ? 0.35 + Double(i) * 0.2 : (sin(t * 0.9 + phaseOff) * 0.5 + 0.5) * 0.85 + 0.1)
                rgb(0xE5E9F0).setFill(); NSBezierPath(roundedRect: NSRect(x: 60, y: r.minY + 46, width: 440, height: 10), xRadius: 5, yRadius: 5).fill()
                rgb(0x2563EB).setFill(); NSBezierPath(roundedRect: NSRect(x: 60, y: r.minY + 46, width: 440 * f, height: 10), xRadius: 5, yRadius: 5).fill()
            }
            // periodic sync button
            NSGradient(starting: rgb(0x3B82F6), ending: rgb(0x2563EB))!.draw(in: NSBezierPath(ovalIn: syncRect), angle: 90)
            text("\u{21BB}", in: syncRect, size: 48, weight: .regular)
            text("Sync now", in: NSRect(x: 40, y: 580, width: 340, height: 30), size: 16, weight: .medium,
                 color: rgb(0x6B7280), align: .right)
            // progress for the whole run
            let frac = CGFloat(min(1, max(0, (now() - workStart) / opts.workSecs)))
            rgb(0xDDE3EC).setFill(); NSBezierPath(roundedRect: NSRect(x: 40, y: 690, width: 480, height: 14), xRadius: 7, yRadius: 7).fill()
            rgb(0x16A34A).setFill(); NSBezierPath(roundedRect: NSRect(x: 40, y: 690, width: max(14, 480 * (frac == 0 && frozen ? 0.55 : frac)), height: 14), xRadius: 7, yRadius: 7).fill()
            text("Overall progress", in: NSRect(x: 0, y: 660, width: b.width, height: 24), size: 14, weight: .medium, color: rgb(0x6B7280))
            if popup { drawPopup() }
        case .complete:
            card(NSRect(x: 40, y: 190, width: 480, height: 200))
            text("Session expired", in: NSRect(x: 40, y: 215, width: 480, height: 70), size: 42, weight: .bold, color: rgb(0x1F2937))
            text("Sign in again to keep working", in: NSRect(x: 40, y: 300, width: 480, height: 40), size: 20,
                 weight: .regular, color: rgb(0x6B7280))
            button(continueRect, "Continue", top: 0x3B82F6, bottom: 0x2563EB, size: 36)
        }
    }

    func drawPopup() {
        rgb(0x0F172A, 0.35).setFill(); bounds.fill()
        let c = NSBezierPath(roundedRect: cardRect, xRadius: 20, yRadius: 20)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.35); sh.shadowBlurRadius = 24
        sh.shadowOffset = NSSize(width: 0, height: -8); sh.set()
        rgb(0xFFFFFF).setFill(); c.fill()
        NSGraphicsContext.restoreGraphicsState()
        let icon = NSRect(x: cardRect.midX - 34, y: cardRect.minY + 22, width: 68, height: 68)
        NSGradient(starting: rgb(0x3B82F6), ending: rgb(0x2563EB))!.draw(in: NSBezierPath(ovalIn: icon), angle: 90)
        text("\u{2713}", in: icon, size: 40, weight: .bold)
        text("Download complete", in: NSRect(x: cardRect.minX, y: cardRect.minY + 100, width: cardRect.width, height: 50),
             size: 30, weight: .bold, color: rgb(0x1F2937))
        text("Your report is ready to open", in: NSRect(x: cardRect.minX, y: cardRect.minY + 150, width: cardRect.width, height: 40),
             size: 17, weight: .regular, color: rgb(0x6B7280))
        if popupClosesAt > 0 {
            button(dismissRect.insetBy(dx: 4, dy: 3), "Dismiss", top: 0xC2410C, bottom: 0x9A3412, size: 32)
        } else {
            button(dismissRect, "Dismiss", top: 0xFB923C, bottom: 0xEA580C, size: 34)
        }
    }
}

// MARK: - App

final class Delegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var activity: NSObjectProtocol?
    let opts: Options
    init(_ o: Options) { opts = o }

    func applicationDidFinishLaunching(_ n: Notification) {
        let view = DeskView(opts: opts)
        if let out = opts.snapshot {
            view.frozen = true
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            NSApp.terminate(nil); return
        }
        window = NSWindow(contentRect: NSRect(origin: .zero, size: DeskView.size),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Demo Desk"
        window.contentView = view
        window.isReleasedWhenClosed = false
        // opts.x / opts.y are the window's top-left in screen points (origin top-left of the main display).
        let screenH = NSScreen.screens[0].frame.height
        let frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: DeskView.size))
        window.setFrameOrigin(NSPoint(x: opts.x, y: screenH - opts.y - frame.height))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Keep timers at full rate while another window is in front (App Nap would stretch the 400 ms close).
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "demo timing")
        DispatchQueue.main.asyncAfter(deadline: .now() + opts.timeout) { NSApp.terminate(nil) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = Delegate(parseOptions())
app.delegate = delegate
app.run()
