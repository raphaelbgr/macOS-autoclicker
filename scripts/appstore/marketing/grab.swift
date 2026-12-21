// grab.swift - still capture of ONE app's windows (main window plus its open menus, popovers,
// sheets and tooltips) with a transparent background, via ScreenCaptureKit.
//   grab --pid <pid> --out file.png [--title <substring>] [--pad 24] [--scale 2]
// Only that application's windows are included, so nothing else on the desktop can appear.
import AppKit
import ScreenCaptureKit
import UniformTypeIdentifiers

func die(_ s: String) -> Never { FileHandle.standardError.write(Data("GRAB_FAIL \(s)\n".utf8)); exit(1) }
var opt: [String: String] = [:]
var it = CommandLine.arguments.dropFirst().makeIterator()
while let k = it.next() { if k.hasPrefix("--"), let v = it.next() { opt[String(k.dropFirst(2))] = v } }
guard let pidS = opt["pid"], let pid = pid_t(pidS), let out = opt["out"] else { die("usage: --pid P --out f.png") }
let pad = CGFloat(Double(opt["pad"] ?? "24") ?? 24)
let scale = CGFloat(Double(opt["scale"] ?? "2") ?? 2)

Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        var wins = content.windows.filter { $0.owningApplication?.processID == pid && $0.frame.width > 4 && $0.frame.height > 4 }
        if let t = opt["title"] { wins = wins.filter { ($0.title ?? "").localizedCaseInsensitiveContains(t) } }
        guard !wins.isEmpty else { die("no windows for pid \(pid)") }
        guard let display = content.displays.first(where: { d in wins.contains { d.frame.intersects($0.frame) } }) ?? content.displays.first
        else { die("no display") }
        var union = wins[0].frame
        for w in wins.dropFirst() { union = union.union(w.frame) }
        union = union.insetBy(dx: -pad, dy: -pad).intersection(display.frame)
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = CGRect(x: union.minX - display.frame.minX, y: union.minY - display.frame.minY, width: union.width, height: union.height)
        cfg.width = Int(union.width * scale); cfg.height = Int(union.height * scale)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = false
        let filter = SCContentFilter(display: display, including: wins)
        let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        guard let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil) else { die("dest") }
        CGImageDestinationAddImage(d, img, nil)
        guard CGImageDestinationFinalize(d) else { die("write") }
        print("GRAB_OK \(out) \(img.width)x\(img.height) windows=\(wins.map { "\($0.windowID):\($0.windowLayer):\(Int($0.frame.width))x\(Int($0.frame.height)):\($0.title ?? "")" })")
        exit(0)
    } catch { die("\(error)") }
}
RunLoop.main.run()
