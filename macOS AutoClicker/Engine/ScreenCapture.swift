//
//  ScreenCapture.swift
//  macOS AutoClicker
//
//  Capture entry points for all four TargetSpec variants, plus the click guard.
//
//  macOS 14+ (every build): pixels come only from PickerCapture, the macOS
//  system picker plus one SCStream. This file never enumerates windows and
//  never takes a screenshot itself.
//
//  macOS 13 (direct download only, where no system picker exists and macOS
//  shows no bypass alert): the legacy CGWindowList path below.
//

import AppKit
import os
import CoreGraphics
import Foundation

/// Snapshot of a single on-screen window (the UI picker shows these).
struct CapturedWindow: Hashable, Identifiable, Sendable {
    var id: CGWindowID { windowID }
    let windowID: CGWindowID
    let ownerName: String
    let windowName: String
    let frame: CGRect       // global display coords
    let ownerPID: pid_t
    let isOnScreen: Bool

    var isEntireScreen: Bool { ownerName == "[Entire Screen]" }
}

enum ScreenCapture {

    // MARK: - Target resolution

    /// Live geometry of the window behind a window-like target. On macOS 14+
    /// that is the window the user picked; nil until one is picked.
    static func resolveWindow(for spec: TargetSpec) -> CapturedWindow? {
        #if !MAS
        if #unavailable(macOS 14.0) { return LegacyCapture.resolveWindow(for: spec) }
        #endif
        return PickerCapture.shared.window(for: spec)
    }

    // MARK: - Captures

    /// The newest picture of the target: the cached frame of the picker's
    /// stream (cropped for a region), or a legacy capture on macOS 13.
    static func capture(for spec: TargetSpec, resolvedWindow: CapturedWindow?) -> CGImage? {
        #if !MAS
        if #unavailable(macOS 14.0) { return LegacyCapture.capture(for: spec, resolvedWindow: resolvedWindow) }
        #endif
        return PickerCapture.shared.latestFrame(for: spec)
    }

    // MARK: - Bring to front

    /// Bring the window's app and the window itself to the front. No AppleScript
    /// (not allowed in the sandboxed build): NSRunningApplication.activate, then
    /// an Accessibility raise of the matching window (the app already needs
    /// Accessibility to post clicks). Returns whether the app is active afterwards.
    @MainActor
    @discardableResult
    static func bringToFront(_ window: CapturedWindow) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: window.ownerPID) else { return false }
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
        raiseViaAccessibility(window)
        return app.isActive
    }

    /// AXRaise the window whose frame matches `window.frame` (within 2 pt) and
    /// mark its app frontmost. No-op when Accessibility is not granted.
    @MainActor
    private static func raiseViaAccessibility(_ window: CapturedWindow) {
        #if MAS
        // The sandbox gives no Accessibility (AX) access; NSRunningApplication.activate only.
        return
        #else
        guard AXIsProcessTrusted() else { return }
        let appElement = AXUIElementCreateApplication(window.ownerPID)
        AXUIElementSetMessagingTimeout(appElement, 0.5)
        _ = AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        for w in windows {
            var posRef: CFTypeRef?, sizeRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &posRef) == .success,
                  AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sizeRef) == .success,
                  let posRef, let sizeRef else { continue }
            var pos = CGPoint.zero, size = CGSize.zero
            guard AXValueGetValue(posRef as! AXValue, .cgPoint, &pos),
                  AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { continue }
            if abs(pos.x - window.frame.origin.x) <= 2, abs(pos.y - window.frame.origin.y) <= 2,
               abs(size.width - window.frame.width) <= 2, abs(size.height - window.frame.height) <= 2 {
                _ = AXUIElementPerformAction(w, kAXRaiseAction as CFString)
                return
            }
        }
        #endif
    }
}


#if !MAS
/// macOS 13 only (direct download): there is no system picker, so windows are
/// listed and captured through CGWindowList. Never used on macOS 14+.
enum LegacyCapture {

    /// Windows suitable for picking: layer 0, not tiny, not this app's own.
    static func listWindows(excludingOwnPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> [CapturedWindow] {
        guard let raw = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly], kCGNullWindowID
        ) as? [[String: Any]] else { return [] }

        var out: [CapturedWindow] = []
        for w in raw {
            let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
            let wname = (w[kCGWindowName as String] as? String) ?? ""
            let wid   = (w[kCGWindowNumber as String] as? Int) ?? 0
            let pid   = (w[kCGWindowOwnerPID as String] as? Int32) ?? 0
            let layer = (w[kCGWindowLayer as String] as? Int) ?? 0

            if layer != 0 { continue }
            if pid == excludingOwnPID { continue }

            guard let boundsDict = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let width  = boundsDict["Width"],
                  let height = boundsDict["Height"] else { continue }
            if width <= 1 || height <= 1 { continue }

            out.append(CapturedWindow(
                windowID: CGWindowID(wid),
                ownerName: owner,
                windowName: wname,
                frame: CGRect(x: boundsDict["X"] ?? 0, y: boundsDict["Y"] ?? 0, width: width, height: height),
                ownerPID: pid,
                isOnScreen: true
            ))
        }
        return out
    }

    static func resolveWindow(for spec: TargetSpec) -> CapturedWindow? {
        let windows = listWindows()
        switch spec {
        case .iphoneMirroring:
            for w in windows where w.ownerName.lowercased() == "iphone mirroring" { return w }
            for w in windows {
                let o = w.ownerName.lowercased()
                if o.contains("iphone mirroring") || o.contains("iphone") || o.contains("mirror") { return w }
            }
            return nil
        case .window(let owner, let windowID):
            if windowID != 0 {
                for w in windows where w.windowID == windowID { return w }
            }
            for w in windows where w.ownerName.lowercased() == owner.lowercased() { return w }
            for w in windows where w.ownerName.lowercased().contains(owner.lowercased()) { return w }
            return nil
        case .region, .fullScreen:
            return nil
        }
    }

    static func capture(for spec: TargetSpec, resolvedWindow: CapturedWindow?) -> CGImage? {
        guard CGPreflightScreenCaptureAccess() else { return nil }
        switch spec {
        case .iphoneMirroring, .window:
            guard let w = resolvedWindow else { return nil }
            return CGWindowListCreateImage(.null, [.optionIncludingWindow], w.windowID, [.boundsIgnoreFraming])
        case .region(let rect):
            return captureArray(in: rect)
        case .fullScreen(let did):
            return captureArray(in: CGDisplayBounds(did))
        }
    }

    /// Composite every on-screen window whose owner isn't this app into one
    /// image clipped to `bounds`, so the app's own UI never pollutes the frame.
    private static func captureArray(in bounds: CGRect) -> CGImage? {
        let ownPID = getpid()
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        let windowIDs: [NSNumber] = raw.compactMap { w in
            let pid = (w[kCGWindowOwnerPID as String] as? Int32) ?? 0
            guard pid != ownPID else { return nil }
            let wid = (w[kCGWindowNumber as String] as? Int) ?? 0
            return wid == 0 ? nil : NSNumber(value: wid)
        }
        guard !windowIDs.isEmpty else { return nil }
        return CGImage(
            windowListFromArrayScreenBounds: bounds,
            windowArray: windowIDs as CFArray,
            imageOption: [.boundsIgnoreFraming]
        )
    }
}
#endif

// MARK: - Click guard

/// Decides whether a click at a point would land on the intended target.
///
/// The capture path can see a window's content even while another window
/// covers it, but the click is posted at screen coordinates and goes to
/// whatever is topmost there. Before every click the engine asks the guard:
/// if the target is not topmost it tries to bring it to the front, and if the
/// point is still covered the click is skipped. Our own app's windows are
/// never clicked, for any target kind.
struct ClickGuard: Sendable {

    /// One on-screen window, as the window server lists it (front to back).
    struct WindowInfo: Sendable, Equatable {
        var windowID: CGWindowID
        var ownerPID: pid_t
        var ownerName: String
        var frame: CGRect
        var layer: Int
        var alpha: Double
    }

    enum Verdict: Equatable, Sendable {
        case ok
        /// Another app's window is topmost at the point.
        case coveredBy(String)
        /// One of this app's own windows is topmost at the point.
        case ownApp
        /// No window at all at the point (target hidden, minimized or moved).
        case notVisible
    }

    /// On-screen windows, topmost first.
    var windowsFrontToBack: @Sendable () -> [WindowInfo]
    /// Activate the target's app and raise its window.
    var bringToFront: @Sendable (CapturedWindow) async -> Void
    var ownPID: pid_t
    /// How long to wait for the window to come to the front after raising it.
    var settleTimeout: TimeInterval = 0.5

    /// Pure decision, so every case is unit-testable with synthetic window lists.
    static func evaluate(point: CGPoint, target: TargetSpec, window: CapturedWindow,
                         windows: [WindowInfo], ownPID: pid_t) -> Verdict {
        let top = windows.first { $0.alpha > 0.01 && $0.frame.contains(point) }
        let checksTarget: Bool
        switch target {
        case .iphoneMirroring, .window: checksTarget = true
        case .region, .fullScreen:      checksTarget = false
        }
        guard let top else { return checksTarget ? .notVisible : .ok }
        if top.ownerPID == ownPID { return .ownApp }
        guard checksTarget else { return .ok }
        if top.windowID == window.windowID || top.ownerPID == window.ownerPID { return .ok }
        return .coveredBy(top.ownerName.isEmpty ? "another window" : top.ownerName)
    }

    /// Evaluate, and for window targets try to raise the target when it is not
    /// already topmost; then re-evaluate until `settleTimeout`.
    func prepare(point: CGPoint, target: TargetSpec, window: CapturedWindow) async -> Verdict {
        var verdict = Self.evaluate(point: point, target: target, window: window,
                                    windows: windowsFrontToBack(), ownPID: ownPID)
        guard verdict != .ok else { return verdict }
        switch target {
        case .region, .fullScreen: return verdict   // nothing to raise
        case .iphoneMirroring, .window: break
        }
        await bringToFront(window)
        let deadline = ProcessInfo.processInfo.systemUptime + settleTimeout
        repeat {
            try? await Task.sleep(nanoseconds: 50_000_000)
            verdict = Self.evaluate(point: point, target: target, window: window,
                                    windows: windowsFrontToBack(), ownPID: ownPID)
        } while verdict != .ok && ProcessInfo.processInfo.systemUptime < deadline
        return verdict
    }

    /// The real window server.
    static let live = ClickGuard(
        windowsFrontToBack: { liveWindows() },
        bringToFront: { window in await MainActor.run { _ = ScreenCapture.bringToFront(window) } },
        ownPID: ProcessInfo.processInfo.processIdentifier
    )

    /// True for a system overlay that spans (almost) a whole display above the
    /// normal window layer. Measured on macOS: the Dock owns a display-sized
    /// layer-20 window and the automation-mode overlay a layer-1000 one; both
    /// pass clicks through in empty areas, so treating them as "covering" would
    /// block every click.
    static func isFullScreenOverlay(frame: CGRect, layer: Int, displays: [CGRect]) -> Bool {
        guard layer > 0 else { return false }
        return displays.contains { d in
            let i = frame.intersection(d)
            return !i.isNull && i.width * i.height >= 0.9 * d.width * d.height
        }
    }

    private static func activeDisplayBounds() -> [CGRect] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).map { CGDisplayBounds($0) }
    }

    /// CGWindowList is ordered front to back. The mouse-cursor overlay is not a
    /// window a click can land on, and display-sized system overlays pass clicks
    /// through, so both are skipped.
    static func liveWindows() -> [WindowInfo] {
        let displays = activeDisplayBounds()
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let cursorLevel = Int(CGWindowLevelForKey(.cursorWindow))
        return raw.compactMap { w in
            let layer = (w[kCGWindowLayer as String] as? Int) ?? 0
            if layer >= cursorLevel { return nil }
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let width = b["Width"], let height = b["Height"] else { return nil }
            let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: width, height: height)
            if isFullScreenOverlay(frame: frame, layer: layer, displays: displays) { return nil }
            return WindowInfo(
                windowID: CGWindowID((w[kCGWindowNumber as String] as? Int) ?? 0),
                ownerPID: pid_t((w[kCGWindowOwnerPID as String] as? Int) ?? 0),
                ownerName: (w[kCGWindowOwnerName as String] as? String) ?? "",
                frame: frame,
                layer: layer,
                alpha: (w[kCGWindowAlpha as String] as? Double) ?? 1)
        }
    }
}
