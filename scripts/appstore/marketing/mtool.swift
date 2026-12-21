// mtool.swift - small window/accessibility helper for the marketing pipeline.
//   mtool winid <owner>                     print the CGWindowID of the owner's largest on-screen window
//   mtool winframe <wid>                    print "x y w h" in screen points
//   mtool wlist                             list every on-screen window: id pid owner layer x y w h title
//   mtool pick <app-pid> <target-wid>       drive the macOS window picker opened by Choose Window...: hover the target window, confirm it is highlighted,
//                                           click its Share This Window button, then wait for the app to show "Watching:"; every step is guarded, exits 1 otherwise
//   mtool place <pid> <x> <y> [<w> <h>]     move (and optionally size) the app's first window via Accessibility
//   mtool axdump <pid> [depth]              print the accessibility tree
//   mtool press <pid> <identifier-or-title> AXPress the first element whose identifier/title/description matches
//   mtool value <pid> <identifier>          print the AXValue/AXTitle of an element
//   mtool click <x> <y>                     real mouse click at screen point
//   mtool scroll <x> <y> <lines>            scroll wheel at a screen point (negative = down)
//   mtool splitters <pid>                   print "x y w h" (screen points) of each AXSplitter
//   mtool drag <x1> <y1> <x2> <y2>          press at 1, drag to 2, release
//   mtool rclick <x> <y>                    real right click
//   mtool key <virtualKey> [cmd|shift|ctrl|opt ...]   key press (e.g. key 43 cmd = Command-comma)
//   mtool pressn <pid> <AXRole> <index> [sheet] [desc]   AXPress the index-th element of a role (inside the AXSheet when "sheet" is given; desc filters on AXDescription)
//   mtool hotkey                            post control-option-command-S
//   mtool activate <pid>                    bring the app to front
//   mtool ensure <pid>                      make the app frontmost with its first window main+focused; exit 1 if not within 3 s
//   mtool isactive <pid>                    print 1 when the app is frontmost and its window is main, else 0
//   mtool keepactive <pid> <seconds>        keep the app active (checks every 30 ms) for the given time
//   mtool crop <in> <out> <x> <y> <w> <h>   crop a PNG (pixels)
import AppKit
import ApplicationServices
import ImageIO
import UniformTypeIdentifiers

func die(_ s: String) -> Never { FileHandle.standardError.write(Data("MTOOL_FAIL \(s)\n".utf8)); exit(1) }
let a = CommandLine.arguments
guard a.count >= 2 else { die("no command") }

func windows(owner: String) -> [[String: Any]] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter { ($0[kCGWindowOwnerName as String] as? String) == owner && ($0[kCGWindowLayer as String] as? Int) == 0 }
}
func bounds(_ w: [String: Any]) -> CGRect {
    let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
    return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
}
func attr(_ e: AXUIElement, _ k: String) -> AnyObject? {
    var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
}
func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func str(_ e: AXUIElement, _ k: String) -> String { (attr(e, k) as? String) ?? "" }
func walk(_ e: AXUIElement, depth: Int, max: Int, _ visit: (AXUIElement, Int) -> Bool) {
    if !visit(e, depth) { return }
    if depth >= max { return }
    for c in children(e) { walk(c, depth: depth + 1, max: max, visit) }
}

switch a[1] {
case "winid":
    guard a.count >= 3 else { die("owner") }
    let best = windows(owner: a[2]).max { bounds($0).width * bounds($0).height < bounds($1).width * bounds($1).height }
    guard let w = best, let id = w[kCGWindowNumber as String] as? Int else { die("no window for \(a[2])") }
    print(id)
case "wlist":
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list {
        let b = bounds(w)
        print("\(w[kCGWindowNumber as String] ?? 0) \(w[kCGWindowOwnerPID as String] ?? 0) \"\(w[kCGWindowOwnerName as String] ?? "")\" L\(w[kCGWindowLayer as String] ?? 0) \(Int(b.minX)) \(Int(b.minY)) \(Int(b.width)) \(Int(b.height)) \"\(w[kCGWindowName as String] ?? "")\"")
    }
case "pick":
    guard a.count >= 4, let apppid = pid_t(a[2]), let twid = UInt32(a[3]) else { die("pick app-pid target-wid [window-name]") }
    let want = a.count >= 5 ? a[4] : ""
    struct WI { var id: UInt32; var pid: pid_t; var owner: String; var name: String; var layer: Int; var r: CGRect }
    func all() -> [WI] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.map { WI(id: UInt32(($0[kCGWindowNumber as String] as? Int) ?? 0), pid: pid_t(($0[kCGWindowOwnerPID as String] as? Int) ?? 0),
                             owner: ($0[kCGWindowOwnerName as String] as? String) ?? "", name: ($0[kCGWindowName as String] as? String) ?? "",
                             layer: ($0[kCGWindowLayer as String] as? Int) ?? 0, r: bounds($0)) }
    }
    func near(_ x: CGRect, _ y: CGRect) -> Bool { abs(x.minX - y.minX) < 3 && abs(x.minY - y.minY) < 3 && abs(x.width - y.width) < 3 && abs(x.height - y.height) < 3 }
    func waitFor(_ secs: Double, _ f: () -> Bool) -> Bool { let end = Date().addingTimeInterval(secs); while Date() < end { if f() { return true }; usleep(100_000) }; return f() }
    // operator rule: never leave the system picker open; press Esc whenever this step ends (success, failure or timeout)
    func closePicker() {
        for _ in 1...4 {
            guard all().contains(where: { $0.name.hasPrefix("SharedContentPicker") }) else { return }
            for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: down); e?.post(tap: .cghidEventTap); usleep(80_000) }
            usleep(600_000)
        }
    }
    func bail(_ s: String) -> Never { closePicker(); die(s) }
    // 1. the system picker is up (its overlay windows belong to Control Centre)
    guard waitFor(6, { all().contains { $0.name.hasPrefix("SharedContentPicker") } }) else { die("system picker did not appear") }
    guard let target = all().first(where: { $0.id == twid }) else { bail("target window \(twid) is not on screen") }
    let ctr = CGPoint(x: target.r.midX, y: target.r.midY)
    // 2. hover the target; the picker draws a WindowHighlightOverlay exactly over it
    for i in 1...6 {
        let f = Double(i) / 6
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: ctr.x - 40 * (1 - f), y: ctr.y - 40 * (1 - f)), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(40_000)
    }
    // 3. after hovering, the picker shows a Share This Window button over the hovered window (accessibility);
    //    it is the guard: found, and inside the target window, or we do not click
    let ccpid = all().first(where: { $0.name.hasPrefix("SharedContentPicker") })!.pid
    var btn: CGPoint?
    func findBtn() -> Bool {
        btn = nil
        walk(AXUIElementCreateApplication(ccpid), depth: 0, max: 14) { e, _ in
            if btn != nil { return false }
            let t = [str(e, kAXTitleAttribute), str(e, kAXDescriptionAttribute), (attr(e, kAXValueAttribute) as? String) ?? ""].joined(separator: " ")
            if (t.contains("Share This Window") || (t.contains("Share \"") && t.contains("\" Window") && (want.isEmpty || t.contains("\"\(want)\"")))), let pv = attr(e, kAXPositionAttribute), let sv = attr(e, kAXSizeAttribute) {
                var p = CGPoint.zero, z = CGSize.zero
                AXValueGetValue(pv as! AXValue, .cgPoint, &p); AXValueGetValue(sv as! AXValue, .cgSize, &z)
                btn = CGPoint(x: p.x + z.width / 2, y: p.y + z.height / 2); return false
            }
            return true
        }
        return btn != nil && target.r.contains(btn!)
    }
    guard waitFor(5, findBtn) else { bail("no Share This Window button inside the target window (button at \(btn.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none"))") }
    let via = "ax"
    let click = btn!
    guard target.r.contains(click) else { bail("share button at \(Int(click.x)),\(Int(click.y)) is outside the target window") }
    for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: click, mouseButton: .left)?.post(tap: .cghidEventTap); usleep(80_000)
    }
    // 4. the app now says what it watches
    let appEl = AXUIElementCreateApplication(apppid)
    var seen = ""
    let ok = waitFor(8, {
        var hit = ""
        walk(appEl, depth: 0, max: 14) { e, _ in
            if !hit.isEmpty { return false }
            for k in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] { if let v = attr(e, k) as? String, v.hasPrefix("Watching:") { hit = v; return false } }
            return true
        }
        seen = hit; return !hit.isEmpty
    })
    guard ok else { bail("app did not report Watching after the click (button via \(via))") }
    closePicker()
    print("picked via=\(via) \(seen)")
case "winframe":
    guard a.count >= 3, let wid = UInt32(a[2]) else { die("wid") }
    let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]] ?? []
    guard let w = list.first else { die("no such window") }
    let b = bounds(w); print("\(Int(b.minX)) \(Int(b.minY)) \(Int(b.width)) \(Int(b.height))")
case "place":
    guard a.count >= 5, let pid = pid_t(a[2]), let x = Double(a[3]), let y = Double(a[4]) else { die("place pid x y [w h]") }
    let app = AXUIElementCreateApplication(pid)
    guard let wins = attr(app, kAXWindowsAttribute) as? [AXUIElement], !wins.isEmpty else { die("no AX window") }
    // the app can own small helper windows (e.g. a 296x20 panel); the main window is the standard window with the largest area
    func area(_ e: AXUIElement) -> Double {
        var z = CGSize.zero
        if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &z) }
        return Double(z.width * z.height)
    }
    let std = wins.filter { str($0, kAXSubroleAttribute) == "AXStandardWindow" }
    let w = (std.isEmpty ? wins : std).max(by: { area($0) < area($1) })!
    let want: (Double, Double)? = (a.count >= 7) ? (Double(a[5]) ?? 0, Double(a[6]) ?? 0) : nil
    func cur() -> (CGPoint, CGSize) {
        var p = CGPoint.zero, z = CGSize.zero
        if let v = attr(w, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = attr(w, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &z) }
        return (p, z)
    }
    var ok = false
    for _ in 0..<8 {
        if let (ww, hh) = want { var sz = CGSize(width: ww, height: hh); AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &sz)!) }
        var p = CGPoint(x: x, y: y)
        let r = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
        if r != .success { die("AX position failed \(r.rawValue)") }
        usleep(300_000)
        let (cp, cz) = cur()
        if abs(cp.x - x) < 1.5 && abs(cp.y - y) < 1.5, want == nil || (abs(cz.width - want!.0) < 1.5 && abs(cz.height - want!.1) < 1.5) { ok = true; break }
    }
    let (fp, fz) = cur()
    print("placed \(Int(fp.x)) \(Int(fp.y)) \(Int(fz.width)) \(Int(fz.height))")
    if !ok { FileHandle.standardError.write(Data("MTOOL_FAIL window did not reach the requested frame\n".utf8)); exit(1) }
case "axdump":
    guard a.count >= 3, let pid = pid_t(a[2]) else { die("pid") }
    let maxD = a.count >= 4 ? Int(a[3]) ?? 8 : 8
    walk(AXUIElementCreateApplication(pid), depth: 0, max: maxD) { e, d in
        print(String(repeating: "  ", count: d) + "\(str(e, kAXRoleAttribute)) id=\(str(e, kAXIdentifierAttribute)) title=\(str(e, kAXTitleAttribute)) desc=\(str(e, kAXDescriptionAttribute))")
        return true
    }
case "press", "value":
    guard a.count >= 4, let pid = pid_t(a[2]) else { die("pid name") }
    var found: AXUIElement?
    walk(AXUIElementCreateApplication(pid), depth: 0, max: 22) { e, _ in
        if found != nil { return false }
        if [kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute].contains(where: { str(e, $0) == a[3] }) { found = e; return false }
        return true
    }
    guard let e = found else { die("element \(a[3]) not found") }
    if a[1] == "press" {
        let r = AXUIElementPerformAction(e, kAXPressAction as CFString)
        if r != .success { die("press failed \(r.rawValue)") }
        print("pressed")
    } else {
        print((attr(e, kAXValueAttribute) as? String) ?? str(e, kAXTitleAttribute))
    }
case "closewin":
    // closewin <pid> <title>: press the close button of that app's window with this exact title (Cmd-W would hit whichever window is key)
    guard a.count >= 4, let pid = pid_t(a[2]) else { die("closewin pid title") }
    let wins = (attr(AXUIElementCreateApplication(pid), kAXWindowsAttribute) as? [AXUIElement]) ?? []
    guard let w = wins.first(where: { str($0, kAXTitleAttribute) == a[3] }) else { die("window \(a[3]) not found") }
    guard let cb = attr(w, kAXCloseButtonAttribute) else { die("window \(a[3]) has no close button") }
    let r = AXUIElementPerformAction(cb as! AXUIElement, kAXPressAction as CFString)
    if r != .success { die("close failed \(r.rawValue)") }
    print("closed \(a[3])")
case "move":
    guard a.count >= 4, let x = Double(a[2]), let y = Double(a[3]) else { die("move x y") }
    for i in 1...6 {
        let f = Double(i) / 6
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x - 40 * (1 - f), y: y - 40 * (1 - f)), mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(40_000)
    }
    print("moved")
case "click":
    guard a.count >= 4, let x = Double(a[2]), let y = Double(a[3]) else { die("click x y") }
    let p = CGPoint(x: x, y: y)
    for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
    }
    print("clicked")
case "scroll":
    guard a.count >= 5, let x = Double(a[2]), let y = Double(a[3]), let n = Int32(a[4]) else { die("scroll x y lines") }
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(80_000)
    CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: n, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
    print("scrolled")
case "splitters":
    guard a.count >= 3, let pid = pid_t(a[2]) else { die("pid") }
    walk(AXUIElementCreateApplication(pid), depth: 0, max: 14) { e, _ in
        if str(e, kAXRoleAttribute) == "AXSplitter" {
            var pos = CGPoint.zero, sz = CGSize.zero
            if let pv = attr(e, kAXPositionAttribute) { AXValueGetValue(pv as! AXValue, .cgPoint, &pos) }
            if let sv = attr(e, kAXSizeAttribute) { AXValueGetValue(sv as! AXValue, .cgSize, &sz) }
            print("\(Int(pos.x)) \(Int(pos.y)) \(Int(sz.width)) \(Int(sz.height))")
        }
        return true
    }
case "drag":
    guard a.count >= 6, let x1 = Double(a[2]), let y1 = Double(a[3]), let x2 = Double(a[4]), let y2 = Double(a[5]) else { die("drag x1 y1 x2 y2") }
    func post(_ t: CGEventType, _ x: Double, _ y: Double) {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap); usleep(40_000)
    }
    post(.mouseMoved, x1, y1); post(.leftMouseDown, x1, y1)
    for i in 1...20 { let f = Double(i) / 20; post(.leftMouseDragged, x1 + (x2 - x1) * f, y1 + (y2 - y1) * f) }
    post(.leftMouseUp, x2, y2); print("dragged")
case "rclick":
    guard a.count >= 4, let x = Double(a[2]), let y = Double(a[3]) else { die("rclick x y") }
    let p = CGPoint(x: x, y: y)
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .right)?.post(tap: .cghidEventTap); usleep(80_000)
    for t in [CGEventType.rightMouseDown, .rightMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .right)?.post(tap: .cghidEventTap); usleep(60_000)
    }
    print("rclicked")
case "key":
    guard a.count >= 3, let vk = UInt16(a[2]) else { die("key vk [mods]") }
    var fl: CGEventFlags = []
    for m in a.dropFirst(3) { switch m { case "cmd": fl.insert(.maskCommand); case "shift": fl.insert(.maskShift); case "ctrl": fl.insert(.maskControl); case "opt": fl.insert(.maskAlternate); default: break } }
    for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: vk, keyDown: down); e?.flags = fl; e?.post(tap: .cghidEventTap); usleep(80_000) }
    print("key posted")
case "pressn":
    guard a.count >= 5, let pid = pid_t(a[2]), let idx = Int(a[4]) else { die("pressn pid role index [sheet] [desc]") }
    let role = a[3]
    let scopeSheet = a.contains("sheet")
    let descFilter = a.count >= 6 && a[5] != "sheet" ? a[5] : (a.count >= 7 ? a[6] : "")
    var hits: [AXUIElement] = []
    func gather(_ e: AXUIElement) { walk(e, depth: 0, max: 16) { c, _ in
        if str(c, kAXRoleAttribute) == role && (descFilter.isEmpty || str(c, kAXDescriptionAttribute) == descFilter) { hits.append(c) }
        return true } }
    if scopeSheet {
        walk(AXUIElementCreateApplication(pid), depth: 0, max: 16) { e, _ in
            if str(e, kAXRoleAttribute) == "AXSheet" { gather(e); return false }
            return true }
    } else { gather(AXUIElementCreateApplication(pid)) }
    guard idx < hits.count else { die("only \(hits.count) \(role)") }
    let r = AXUIElementPerformAction(hits[idx], kAXPressAction as CFString)
    if r != .success { die("pressn failed \(r.rawValue)") }
    print("pressed \(role) \(idx) of \(hits.count)")
case "hotkey":
    let flags: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: 1 /* S */, keyDown: down)
        e?.flags = flags; e?.post(tap: .cghidEventTap); usleep(80_000)
    }
    print("hotkey posted")
case "activate":
    guard a.count >= 3, let pid = pid_t(a[2]), let app = NSRunningApplication(processIdentifier: pid) else { die("pid") }
    app.activate(options: [.activateIgnoringOtherApps]); print("activated")
case "ensure", "isactive", "keepactive":
    guard a.count >= 3, let pid = pid_t(a[2]), let nsapp = NSRunningApplication(processIdentifier: pid) else { die("pid") }
    let axapp = AXUIElementCreateApplication(pid)
    func mainWin() -> AXUIElement? {
        guard let ws = attr(axapp, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        func ar(_ e: AXUIElement) -> Double { var z = CGSize.zero; if let v = attr(e, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &z) }; return Double(z.width * z.height) }
        let std = ws.filter { str($0, kAXSubroleAttribute) == "AXStandardWindow" }
        return (std.isEmpty ? ws : std).max(by: { ar($0) < ar($1) })
    }
    func isActive() -> Bool {
        // NSRunningApplication.isActive is refreshed through the run loop; a CLI that only sleeps reads a stale value,
        // so spin the run loop briefly and also accept the frontmost-application pid.
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        guard nsapp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        guard let first = mainWin() else { return false }
        return (attr(first, kAXMainAttribute) as? Bool) ?? false
    }
    func bring() {
        nsapp.activate(options: [.activateIgnoringOtherApps])
        AXUIElementSetAttributeValue(axapp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if let w = mainWin() {
            AXUIElementPerformAction(w, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(w, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
    }
    if a[1] == "isactive" { print(isActive() ? "1" : "0") }
    else if a[1] == "ensure" {
        for _ in 0..<60 { if isActive() { print("active"); exit(0) }; bring(); usleep(50_000) }
        // diagnostic: who is in front, and what the target app reports
        let front = NSWorkspace.shared.frontmostApplication
        let wins = (attr(axapp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        let ws = wins.map { "\(str($0, kAXSubroleAttribute)) main=\((attr($0, kAXMainAttribute) as? Bool) ?? false) title=\(str($0, kAXTitleAttribute))" }.joined(separator: " | ")
        FileHandle.standardError.write(Data("MTOOL_FAIL app did not become active: frontmost=\(front?.localizedName ?? "?") bundle=\(front?.bundleIdentifier ?? "?") pid=\(front?.processIdentifier ?? 0); target pid=\(pid) isActive=\(nsapp.isActive) windows=[\(ws)]\n".utf8)); exit(1)
    } else {
        let secs = a.count >= 4 ? Double(a[3]) ?? 60 : 60
        let end = Date().addingTimeInterval(secs)
        while Date() < end { if !isActive() { bring() }; usleep(30_000) }
    }
case "crop":
    guard a.count >= 8, let x = Int(a[4]), let y = Int(a[5]), let w = Int(a[6]), let h = Int(a[7]),
          let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: a[2]) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
          let c = img.cropping(to: CGRect(x: x, y: y, width: w, height: h)),
          let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: a[3]) as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { die("crop failed") }
    CGImageDestinationAddImage(d, c, nil); _ = CGImageDestinationFinalize(d); print("cropped")
default: die("unknown command \(a[1])")
}
