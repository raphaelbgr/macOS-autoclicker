//
//  PickerCapture.swift
//  macOS AutoClicker
//
//  The only way pixels reach the app on macOS 14+: the macOS system picker
//  (SCContentSharingPicker) hands over a content filter for the window or
//  display the user chose, and ONE SCStream built from that exact filter
//  delivers frames. The app never enumerates windows or screenshots anything
//  itself, so macOS shows no "bypass the system private window picker" alert
//  and the app needs no Screen Recording permission.
//
//  Measured facts this design rests on (spike, macOS 27.2):
//    - The picker's filter works with SCStream and fails with a screenshot
//      call (-3801); a filter rebuilt from the picker's SCWindow fails too.
//    - The filter does not survive a relaunch, so every launch re-picks.
//    - SCStream only delivers a frame when content changes, so the latest
//      frame is cached.
//    - A resize keeps the configured pixel size until updateConfiguration.
//    - Target app quit -> the stream stops with error -3815.
//
//  Use pattern: `choose(_:)` once, then `acquire()` / `release()` around any
//  period that needs frames (Capture Now, a running automation). The stream
//  runs only while somebody holds it, so the menu-bar sharing indicator goes
//  away when the app is idle.
//

import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import os
@preconcurrency import ScreenCaptureKit

/// What the user chose in the system picker.
struct PickedContent: Equatable, Sendable {
    enum Kind: Sendable { case window, display }
    var kind: Kind
    /// 0 for a display.
    var windowID: CGWindowID
    var ownerName: String
    var ownerPID: pid_t
    var title: String
    /// 0 for a window.
    var displayID: CGDirectDisplayID
    /// Global rectangle in points, as the picker reported it at pick time.
    var contentRect: CGRect
    /// Pixels per point of the picked content.
    var pointPixelScale: CGFloat

    /// "Calculator — Calculator" style text for the UI.
    var summary: String {
        switch kind {
        case .window:
            if title.isEmpty || title == ownerName { return ownerName }
            return "\(ownerName) — \(title)"
        case .display:
            return "Display \(displayID)"
        }
    }
}

/// One capture session. State is lock-protected so the engine (a background
/// actor) can read `latestFrame` synchronously; everything that talks to the
/// system picker or the stream runs on the main actor.
final class PickerCapture: ObservableObject, @unchecked Sendable {

    static let shared = PickerCapture()

    enum Mode: Sendable { case window, display }

    /// SCStream error code when the captured window or app is gone.
    static let targetGoneCode = -3815

    private static let log = Logger(subsystem: "com.fastsoftware.mac-autoclicker", category: "picker")

    // MARK: - State

    private enum StreamState { case stopped, starting, running }

    private let lock = NSLock()
    private var _picked: PickedContent?
    private var _filter: AnyObject?           // SCContentFilter, 14+
    private var _useCount = 0
    private var _streamState = StreamState.stopped
    private var _configuredSize: (width: Int, height: Int)?
    private var _buffer: CVPixelBuffer?
    private var _frameSeq = 0
    private var _cache: (seq: Int, crop: CGRect?, image: CGImage)?
    private var backendBox: AnyObject?        // PickerBackend, 14+
    private var sizeWatcher: Task<Void, Never>?
    private let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// Called on the main thread when the stream dies or the target goes away.
    /// The message is user-facing.
    var onFailure: ((String) -> Void)?

    init() {
        // A quit while frames flow must end the stream, or the system keeps
        // listing this app as "Currently Sharing" and the next launch's picker
        // shows that panel instead of the window chooser.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            self?.stopForTermination()
        }
        installTerminationSignalHandlers()
    }

    /// SIGTERM / SIGINT / SIGHUP skip AppKit's willTerminate, so a stopped test
    /// run or a `kill` left the picker bar and the sharing session behind.
    /// Route them through the same cleanup, then exit.
    private var signalSources: [DispatchSourceSignal] = []
    private func installTerminationSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInitiated))
            src.setEventHandler { [weak self] in
                Self.log.notice("signal \(sig, privacy: .public): ending picker and stream before exit")
                self?.stopForTermination()
                exit(0)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    /// Ends the stream before the process exits (waits at most one second).
    private func stopForTermination() {
        guard #available(macOS 14.0, *), backendBox != nil else { return }
        let backend = backend14()
        let done = DispatchSemaphore(value: 0)
        Task { await backend.stop(); backend.cancelPicking(reason: "app terminating"); done.signal() }
        _ = done.wait(timeout: .now() + 1)
    }

    /// Give up on a picker that was presented but never answered (macOS showed
    /// the sharing panel instead, or the user wants out). `choose` then returns nil.
    @MainActor
    func cancelPicking() {
        guard #available(macOS 14.0, *), backendBox != nil else { return }
        backend14().cancelPicking(reason: "user reset")
    }

    /// The current selection (nil = nothing picked in this launch).
    var picked: PickedContent? {
        lock.lock(); defer { lock.unlock() }
        return _picked
    }

    /// Whether a stream is running right now (the menu-bar indicator shows).
    var isStreaming: Bool {
        lock.lock(); defer { lock.unlock() }
        return _streamState == .running
    }

    private func publish() {
        DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
    }

    // MARK: - Needs picking

    /// True where the system picker is the capture path (macOS 14+). On macOS 13
    /// (direct download only) the legacy path needs no pick.
    static var pickerAvailable: Bool {
        #if DEBUG
        if fakeEnabled { return true }
        #endif
        if #available(macOS 14.0, *) { return true }
        return false
    }

    /// Pure rule: does `picked` satisfy what `spec` needs to capture?
    static func satisfies(_ spec: TargetSpec, picked: PickedContent?) -> Bool {
        guard let p = picked else { return false }
        switch spec {
        case .iphoneMirroring:
            return p.kind == .window
        case .window(_, let windowID):
            return p.kind == .window && windowID != 0 && p.windowID == windowID
        case .region(let rect):
            return p.kind == .display
                && p.contentRect.contains(CGPoint(x: rect.midX, y: rect.midY))
        case .fullScreen(let did):
            return p.kind == .display && p.displayID == did
        }
    }

    /// The saved target has no live selection in this launch: the user must
    /// choose it in the system picker (again).
    func needsPicking(for spec: TargetSpec) -> Bool {
        guard Self.pickerAvailable else { return false }
        return !Self.satisfies(spec, picked: picked)
    }

    /// Which picker a target needs.
    static func mode(for spec: TargetSpec) -> Mode {
        switch spec {
        case .iphoneMirroring, .window: return .window
        case .region, .fullScreen:      return .display
        }
    }

    // MARK: - Pure math (unit-tested)

    /// Native pixel size of `contentRect` at `scale` pixels per point.
    static func pixelSize(contentRect: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        let s = scale > 0 ? scale : 1
        return (max(1, Int((contentRect.width * s).rounded())),
                max(1, Int((contentRect.height * s).rounded())))
    }

    /// New configuration size when the live bounds no longer match the
    /// configured one, nil while they still match (a resize keeps the old
    /// pixel size until the stream is reconfigured).
    static func resizedPixelSize(configured: (width: Int, height: Int),
                                 liveBounds: CGRect, scale: CGFloat) -> (width: Int, height: Int)? {
        guard liveBounds.width > 1, liveBounds.height > 1 else { return nil }
        let live = pixelSize(contentRect: liveBounds, scale: scale)
        return (live.width == configured.width && live.height == configured.height) ? nil : live
    }

    /// Region in global points -> crop rectangle in frame pixels (top-left
    /// origin), clamped to the frame. Nil when the region misses the frame.
    static func cropRect(region: CGRect, displayBounds: CGRect, scale: CGFloat,
                         frameWidth: Int, frameHeight: Int) -> CGRect? {
        let s = scale > 0 ? scale : 1
        let x0 = ((region.minX - displayBounds.minX) * s).rounded()
        let y0 = ((region.minY - displayBounds.minY) * s).rounded()
        let x1 = ((region.maxX - displayBounds.minX) * s).rounded()
        let y1 = ((region.maxY - displayBounds.minY) * s).rounded()
        let clamped = CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight)
            .intersection(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        return (clamped.isNull || clamped.width < 1 || clamped.height < 1) ? nil : clamped
    }

    /// User-facing text for a stream failure.
    static func failureMessage(for error: Error, kind: PickedContent.Kind?) -> String {
        let what = kind == .display ? "display" : "window"
        if (error as NSError).code == targetGoneCode {
            return "The \(what) being watched is gone (closed or its app quit). Pick the \(what) again."
        }
        return "Capture stopped: \((error as NSError).localizedDescription) Pick the \(what) again."
    }

    // MARK: - Live window geometry

    /// Bounds of a window by id through CGWindowList, which needs no Screen
    /// Recording permission for bounds, owner and pid.
    static func liveWindow(id: CGWindowID) -> CapturedWindow? {
        guard id != 0,
              let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let w = raw.first(where: { ($0[kCGWindowNumber as String] as? Int) == Int(id) }),
              let b = w[kCGWindowBounds as String] as? [String: CGFloat],
              let width = b["Width"], let height = b["Height"] else { return nil }
        return CapturedWindow(
            windowID: id,
            ownerName: (w[kCGWindowOwnerName as String] as? String) ?? "",
            windowName: (w[kCGWindowName as String] as? String) ?? "",
            frame: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: width, height: height),
            ownerPID: pid_t((w[kCGWindowOwnerPID as String] as? Int) ?? 0),
            isOnScreen: (w[kCGWindowIsOnscreen as String] as? Bool) ?? false)
    }

    /// The picked window's live geometry for window-like targets; nil when it
    /// is not picked or has disappeared. Region and full-screen need none.
    func window(for spec: TargetSpec) -> CapturedWindow? {
        switch spec {
        case .region, .fullScreen:
            return nil
        case .iphoneMirroring, .window:
            guard Self.satisfies(spec, picked: picked), let p = picked else { return nil }
            #if DEBUG
            if Self.fakeEnabled {
                return CapturedWindow(windowID: p.windowID, ownerName: p.ownerName, windowName: p.title,
                                      frame: p.contentRect, ownerPID: p.ownerPID, isOnScreen: true)
            }
            #endif
            return Self.liveWindow(id: p.windowID)
        }
    }

    // MARK: - Frames

    /// The newest frame, untouched.
    func latestFrame() -> CGImage? { latestFrame(for: nil) }

    /// The newest frame for a target: windows and displays as delivered,
    /// regions cropped to the drawn rectangle. Converted lazily and cached
    /// per frame, so a busy stream costs nothing while nobody asks.
    func latestFrame(for spec: TargetSpec?) -> CGImage? {
        #if DEBUG
        if Self.fakeEnabled { return Self.fakeFrame() }
        #endif
        lock.lock()
        guard let buffer = _buffer, let p = _picked else { lock.unlock(); return nil }
        let seq = _frameSeq
        var crop: CGRect?
        if case .region(let rect)? = spec {
            let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
            crop = Self.cropRect(region: rect, displayBounds: p.contentRect,
                                 scale: p.pointPixelScale, frameWidth: w, frameHeight: h)
            if crop == nil { lock.unlock(); return nil }
        }
        if let c = _cache, c.seq == seq, c.crop == crop { lock.unlock(); return c.image }
        lock.unlock()

        var ci = CIImage(cvPixelBuffer: buffer)
        if let crop {
            // Core Image's origin is bottom-left; the crop rect is top-left.
            ci = ci.cropped(to: CGRect(x: crop.minX, y: ci.extent.height - crop.maxY,
                                       width: crop.width, height: crop.height))
        }
        guard let image = ciContext.createCGImage(ci, from: ci.extent, format: .BGRA8,
                                                  colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return nil }
        lock.lock(); _cache = (seq, crop, image); lock.unlock()
        return image
    }

    /// Backend callback (any thread): a new frame arrived.
    fileprivate func store(buffer: CVPixelBuffer) {
        lock.lock()
        _buffer = buffer
        _frameSeq += 1
        lock.unlock()
    }

    private var frameSeq: Int { lock.lock(); defer { lock.unlock() }; return _frameSeq }

    // MARK: - Choosing (main actor)

    /// Show the system picker. Returns the selection, or nil when the user
    /// cancelled or the picker failed to start.
    @MainActor
    func choose(_ mode: Mode) async -> PickedContent? {
        #if DEBUG
        if Self.fakeEnabled {
            let p = Self.fakePicked(mode)
            lock.lock(); _picked = p; lock.unlock()
            publish()
            return p
        }
        #endif
        guard #available(macOS 14.0, *) else { return nil }
        // A new choice replaces the old one: stop its stream first.
        let wasHeld = holdCountForRestart()
        Self.log.notice("choose: streamState=\(self.streamStateName(), privacy: .public) holds=\(wasHeld, privacy: .public)")
        await stopStream()
        let backend = backend14()
        guard let filter = await backend.present(mode) else {
            if wasHeld > 0 { await startStreamIfNeeded() }
            return nil
        }
        let content = Self.describe(filter, mode: mode)
        lock.lock()
        _picked = content
        _filter = filter
        _buffer = nil
        _cache = nil
        lock.unlock()
        publish()
        Self.log.notice("picked \(content.summary, privacy: .public) windowID=\(content.windowID, privacy: .public) scale=\(Double(content.pointPixelScale), privacy: .public)")
        if wasHeld > 0 { await startStreamIfNeeded() }
        return content
    }

    private func streamStateName() -> String {
        lock.lock(); defer { lock.unlock() }
        return String(describing: _streamState)
    }

    private func holdCountForRestart() -> Int {
        lock.lock(); defer { lock.unlock() }
        return _useCount
    }

    @available(macOS 14.0, *)
    private func backend14() -> PickerBackend {
        if let b = backendBox as? PickerBackend { return b }
        let b = PickerBackend(owner: self)
        backendBox = b
        return b
    }

    /// Turn the picker's filter into app-level facts. Window identity comes
    /// from the picker's own SCWindow on 15.2+, and from matching the filter's
    /// rectangle against the window server's list before that.
    @available(macOS 14.0, *)
    private static func describe(_ filter: SCContentFilter, mode: Mode) -> PickedContent {
        let rect = filter.contentRect
        let scale = CGFloat(filter.pointPixelScale)
        if #available(macOS 15.2, *) {
            if let w = filter.includedWindows.first {
                return PickedContent(kind: .window, windowID: w.windowID,
                                     ownerName: w.owningApplication?.applicationName ?? "",
                                     ownerPID: w.owningApplication?.processID ?? 0,
                                     title: w.title ?? "", displayID: 0,
                                     contentRect: rect, pointPixelScale: scale)
            }
            if let d = filter.includedDisplays.first {
                return PickedContent(kind: .display, windowID: 0, ownerName: "", ownerPID: 0, title: "",
                                     displayID: d.displayID, contentRect: rect, pointPixelScale: scale)
            }
        }
        if mode == .display {
            return PickedContent(kind: .display, windowID: 0, ownerName: "", ownerPID: 0, title: "",
                                 displayID: displayID(matching: rect), contentRect: rect, pointPixelScale: scale)
        }
        let match = windowID(matching: rect)
        return PickedContent(kind: .window, windowID: match?.id ?? 0,
                             ownerName: match?.owner ?? "", ownerPID: match?.pid ?? 0,
                             title: match?.title ?? "", displayID: 0,
                             contentRect: rect, pointPixelScale: scale)
    }

    private static func displayID(matching rect: CGRect) -> CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        return ids.prefix(Int(n)).first { CGDisplayBounds($0) == rect } ?? CGMainDisplayID()
    }

    /// macOS 14.0 to 15.1: the picker's filter names no window, so find the
    /// on-screen window whose bounds equal the filter's rectangle.
    private static func windowID(matching rect: CGRect) -> (id: CGWindowID, owner: String, pid: pid_t, title: String)? {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        for w in raw {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? Int, pid_t(pid) != own,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                  abs(x - rect.minX) <= 1, abs(y - rect.minY) <= 1,
                  abs(width - rect.width) <= 1, abs(height - rect.height) <= 1,
                  let id = w[kCGWindowNumber as String] as? Int else { continue }
            return (CGWindowID(id), (w[kCGWindowOwnerName as String] as? String) ?? "",
                    pid_t(pid), (w[kCGWindowName as String] as? String) ?? "")
        }
        return nil
    }

    /// Forget the selection (used after a failure, and by tests).
    func drop() {
        lock.lock()
        _picked = nil; _filter = nil; _buffer = nil; _cache = nil
        _configuredSize = nil
        lock.unlock()
        publish()
    }

    /// Test seam: install a selection without the system picker.
    func install(picked: PickedContent?) {
        lock.lock(); _picked = picked; lock.unlock()
        publish()
    }

    // MARK: - Holding the stream

    /// Start frames and wait for the first one. Returns true when a frame
    /// arrived, and only then is the stream held: pair it with `release()`.
    /// Returns false (holding nothing) when nothing is picked or no frame came.
    @MainActor
    func acquire(timeout: TimeInterval = 5) async -> Bool {
        guard Self.pickerAvailable else { return true }
        #if DEBUG
        if Self.fakeEnabled { lock.lock(); _useCount += 1; lock.unlock(); return true }
        #endif
        guard picked != nil else { return false }
        // Already streaming with a frame in hand (another holder): a static
        // window sends no new frames, so do not wait for one.
        lock.lock()
        let alreadyFlowing = _streamState == .running && _buffer != nil
        _useCount += 1
        lock.unlock()
        if alreadyFlowing { return true }
        let before = frameSeq
        await startStreamIfNeeded()
        let deadline = Date().addingTimeInterval(timeout)
        while frameSeq == before, Date() < deadline, isStreaming {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if frameSeq > before { return true }
        release()
        return false
    }

    /// Give back one `acquire()`. The stream stops when nobody holds it.
    @MainActor
    func release() {
        lock.lock()
        _useCount = max(0, _useCount - 1)
        let idle = _useCount == 0
        lock.unlock()
        if idle { Task { @MainActor in await self.stopStream(onlyIfIdle: true) } }
    }

    @MainActor
    private func startStreamIfNeeded() async {
        guard #available(macOS 14.0, *) else { return }
        lock.lock()
        guard _streamState == .stopped, let filter = _filter as? SCContentFilter, let p = _picked else {
            lock.unlock(); return
        }
        _streamState = .starting
        lock.unlock()

        // Size from the window's live bounds when known: it may have been
        // resized since the pick.
        let live = p.kind == .window ? Self.liveWindow(id: p.windowID)?.frame : nil
        let size = Self.pixelSize(contentRect: live ?? filter.contentRect, scale: p.pointPixelScale)
        do {
            try await backend14().start(filter: filter, width: size.width, height: size.height)
            lock.lock()
            _streamState = .running
            _configuredSize = size
            let stillHeld = _useCount > 0
            lock.unlock()
            publish()
            if !stillHeld { await stopStream(); return }
            startSizeWatcher()
        } catch {
            lock.lock(); _streamState = .stopped; lock.unlock()
            handleStreamError(error)
        }
    }

    @MainActor
    private func stopStream(onlyIfIdle: Bool = false) async {
        lock.lock()
        if onlyIfIdle && _useCount > 0 { lock.unlock(); return }   // re-acquired meanwhile
        lock.unlock()
        sizeWatcher?.cancel(); sizeWatcher = nil
        lock.lock()
        let was = _streamState
        _streamState = .stopped
        _configuredSize = nil
        _buffer = nil
        _cache = nil
        lock.unlock()
        if was != .stopped, #available(macOS 14.0, *) { await backend14().stop() }
        publish()
    }

    /// A resize keeps the configured pixel size, so watch the live bounds and
    /// reconfigure when they change.
    @MainActor
    private func startSizeWatcher() {
        sizeWatcher?.cancel()
        sizeWatcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, let p = self.picked, p.kind == .window,
                      let live = Self.liveWindow(id: p.windowID)?.frame else { continue }
                self.lock.lock(); let configured = self._configuredSize; self.lock.unlock()
                guard let configured,
                      let size = Self.resizedPixelSize(configured: configured, liveBounds: live,
                                                       scale: p.pointPixelScale) else { continue }
                if #available(macOS 14.0, *) {
                    do {
                        try await self.backend14().reconfigure(width: size.width, height: size.height)
                        self.lock.lock(); self._configuredSize = size; self.lock.unlock()
                        Self.log.notice("stream resized to \(size.width, privacy: .public)x\(size.height, privacy: .public)")
                    } catch {
                        self.handleStreamError(error)
                        return
                    }
                }
            }
        }
    }

    // MARK: - Failure

    /// Backend callback: the stream stopped with an error.
    fileprivate func streamStopped(error: Error) {
        DispatchQueue.main.async { [weak self] in self?.handleStreamError(error) }
    }

    /// Every stream error ends the session: drop the selection, mark the
    /// target as needing a pick, and tell the owner so it can stop the run.
    /// Never silent, never retried in a loop.
    func handleStreamError(_ error: Error) {
        lock.lock()
        let kind = _picked?.kind
        _picked = nil; _filter = nil; _buffer = nil; _cache = nil
        _streamState = .stopped
        _configuredSize = nil
        _useCount = 0
        lock.unlock()
        sizeWatcher?.cancel(); sizeWatcher = nil
        let message = Self.failureMessage(for: error, kind: kind)
        Self.log.error("stream failed: \(String(describing: error), privacy: .public)")
        publish()
        Task { @MainActor in
            if #available(macOS 14.0, *) { await self.backend14().stop() }
        }
        let handler = onFailure
        if Thread.isMainThread {
            handler?(message)
        } else {
            DispatchQueue.main.async { handler?(message) }
        }
    }

    // MARK: - Test frame source (DEBUG only)

#if DEBUG
    /// UI tests cannot drive the system picker, so with `-uitest-fake-picker`
    /// the "pick" returns a fixed fake window and frames come from a drawn
    /// fixture image. Compiled out of release builds.
    static var fakeEnabled: Bool {
        AppPersistence.current.isUITest && ProcessInfo.processInfo.arguments.contains("-uitest-fake-picker")
    }

    static func fakePicked(_ mode: Mode) -> PickedContent {
        switch mode {
        case .window:
            // `-uitest-fake-picker-name "<text>"` sets the whole shown name (used for the help screenshots).
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-uitest-fake-picker-name"), args.indices.contains(i + 1) {
                let name = args[i + 1]
                // `-uitest-fake-picker-window <windowID>,<pid>`: the real window the fake stands for, so the click guard
                // (which compares window IDs front to back) lets the app's clicks reach it.
                var wid: CGWindowID = 90001, opid: pid_t = 0
                if let j = args.firstIndex(of: "-uitest-fake-picker-window"), args.indices.contains(j + 1) {
                    let parts = args[j + 1].split(separator: ",")
                    if parts.count == 2, let w = UInt32(parts[0]), let p = Int32(parts[1]) { wid = w; opid = p }
                }
                return PickedContent(kind: .window, windowID: wid, ownerName: name, ownerPID: opid,
                                     title: name, displayID: 0,
                                     contentRect: fakeRect ?? CGRect(x: 200, y: 120, width: 480, height: 320), pointPixelScale: 2)
            }
            return PickedContent(kind: .window, windowID: 90001, ownerName: "Fake Target App", ownerPID: 0,
                                 title: "Fixture", displayID: 0,
                                 contentRect: CGRect(x: 200, y: 120, width: 480, height: 320), pointPixelScale: 2)
        case .display:
            let did = CGMainDisplayID()
            return PickedContent(kind: .display, windowID: 0, ownerName: "", ownerPID: 0, title: "",
                                 displayID: did, contentRect: CGDisplayBounds(did), pointPixelScale: 2)
        }
    }

    private static let fakeImage: CGImage? = {
        let w = 960, h = 640
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.4, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 300, y: 240, width: 360, height: 160))
        return ctx.makeImage()
    }()

    /// `-uitest-fake-picker-rect x,y,w,h`: the screen rectangle (points) the fake window occupies, so clicks land on a real window there.
    private static var fakeRect: CGRect? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-uitest-fake-picker-rect"), args.indices.contains(i + 1) else { return nil }
        let v = args[i + 1].split(separator: ",").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
    }

    /// `-uitest-fake-picker-image a.png,b.png,...`: still images fed as frames, one after another
    /// (`-uitest-fake-picker-period <seconds>`, default 2.5). Files only; nothing is captured from the screen.
    private static let fakeImages: [CGImage] = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-uitest-fake-picker-image"), args.indices.contains(i + 1) else { return [] }
        return args[i + 1].split(separator: ",").compactMap { path in
            guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: String(path)) as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
    }()
    private static let fakeStart = Date()
    private static let fakePeriod: Double = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-uitest-fake-picker-period"), args.indices.contains(i + 1), let d = Double(args[i + 1]), d > 0 { return d }
        return 2.5
    }()

    static func fakeFrame() -> CGImage? {
        guard !fakeImages.isEmpty else { return fakeImage }
        let k = Int(Date().timeIntervalSince(fakeStart) / fakePeriod) % fakeImages.count
        return fakeImages[k]
    }
#endif
}

// MARK: - System picker + stream (macOS 14+)

@available(macOS 14.0, *)
private final class PickerBackend: NSObject, SCContentSharingPickerObserver, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {

    private weak var owner: PickerCapture?
    private let lock = NSLock()
    private var pending: CheckedContinuation<SCContentFilter?, Never>?
    private var stream: SCStream?
    private var configuration: SCStreamConfiguration?
    private let frameQueue = DispatchQueue(label: "com.fastsoftware.mac-autoclicker.picker-frames", qos: .userInitiated)
    private static let log = Logger(subsystem: "com.fastsoftware.mac-autoclicker", category: "picker")
    /// How long a presented picker may stay unanswered before the app gives up waiting.
    private static let pickTimeoutSeconds: UInt64 = 90
    private var pickSeq = 0

    init(owner: PickerCapture) { self.owner = owner }

    private var hasLiveStream: Bool { lock.lock(); defer { lock.unlock() }; return stream != nil }

    // MARK: Picker

    @MainActor
    func present(_ mode: PickerCapture.Mode) async -> SCContentFilter? {
        if hasLiveStream {
            Self.log.error("picker: a stream is still alive at present(); stopping it first")
            await stop()
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<SCContentFilter?, Never>) in
            lock.lock()
            let stale = pending
            pending = cont
            lock.unlock()
            stale?.resume(returning: nil)

            let picker = SCContentSharingPicker.shared
            // A picker left active by an earlier session (or a stream that was never
            // stopped) makes macOS show the sharing panel instead of the chooser.
            // Start every presentation from a clean slate.
            Self.log.notice("picker: before present isActive=\(picker.isActive, privacy: .public) maxStreams=\(picker.maximumStreamCount.map(String.init) ?? "nil", privacy: .public) hadStaleWaiter=\(stale != nil, privacy: .public)")
            picker.isActive = false
            picker.remove(self)
            // The system default here is 1, which hides the chooser and shows the
            // "Currently Sharing / Stop Sharing" panel whenever macOS still counts one
            // stream for this app (a stale session, a stream not stopped yet).
            picker.maximumStreamCount = nil
            var cfg = SCContentSharingPickerConfiguration()
            cfg.allowedPickerModes = (mode == .window) ? .singleWindow : .singleDisplay
            if let bundleID = Bundle.main.bundleIdentifier { cfg.excludedBundleIDs = [bundleID] }
            picker.defaultConfiguration = cfg
            picker.add(self)
            Self.log.notice("picker: after reset maxStreams=\(picker.maximumStreamCount.map(String.init) ?? "nil", privacy: .public)")
            Self.log.notice("picker: add observer, isActive=true, present() mode=\(mode == .window ? "window" : "display", privacy: .public)")
            picker.isActive = true
            picker.present()
            lock.lock(); pickSeq += 1; let seq = pickSeq; lock.unlock()
            // Never wait forever: if macOS shows no picker (or it is never answered), give up.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: Self.pickTimeoutSeconds * 1_000_000_000)
                self?.timeOut(seq: seq)
            }
        }
    }

    /// Resolve a presented-but-unanswered picker with "nothing chosen" and close
    /// the picker session, so the next `present` starts clean.
    func cancelPicking(reason: String) {
        lock.lock(); let waiting = pending != nil; lock.unlock()
        Self.log.notice("picker: cancelPicking reason=\(reason, privacy: .public) waiting=\(waiting, privacy: .public)")
        finishPicking(nil)
    }

    private func timeOut(seq: Int) {
        lock.lock(); let waiting = pending != nil && seq == pickSeq; lock.unlock()
        guard waiting else { return }
        Self.log.notice("picker: no answer after \(Self.pickTimeoutSeconds, privacy: .public)s, giving up")
        finishPicking(nil)
    }

    private func finishPicking(_ filter: SCContentFilter?) {
        Self.log.notice("picker: finish, filter=\(filter != nil, privacy: .public), isActive=false")
        lock.lock()
        let cont = pending
        pending = nil
        lock.unlock()
        let picker = SCContentSharingPicker.shared
        picker.isActive = false
        picker.remove(self)
        cont?.resume(returning: filter)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Self.log.notice("picker: didCancelFor")
        finishPicking(nil)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Self.log.notice("picker: didUpdateWith")
        finishPicking(filter)
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Self.log.error("picker: startDidFail \(String(describing: error), privacy: .public)")
        finishPicking(nil)
    }

    // MARK: Stream

    private func makeConfiguration(width: Int, height: Int) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        // Native pixels (content points x pixels per point): stored reference
        // images and action x/y are in this space.
        c.width = width
        c.height = height
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.minimumFrameInterval = CMTime(value: 1, timescale: 15)
        c.queueDepth = 4
        c.pixelFormat = kCVPixelFormatType_32BGRA
        return c
    }

    func start(filter: SCContentFilter, width: Int, height: Int) async throws {
        let cfg = makeConfiguration(width: width, height: height)
        let st = SCStream(filter: filter, configuration: cfg, delegate: self)
        try st.addStreamOutput(self, type: .screen, sampleHandlerQueue: frameQueue)
        lock.lock(); stream = st; configuration = cfg; lock.unlock()
        Self.log.notice("stream: startCapture \(width, privacy: .public)x\(height, privacy: .public)")
        try await st.startCapture()
    }

    func reconfigure(width: Int, height: Int) async throws {
        lock.lock(); let st = stream; let cfg = configuration; lock.unlock()
        guard let st, let cfg else { return }
        cfg.width = width
        cfg.height = height
        try await st.updateConfiguration(cfg)
    }

    func stop() async {
        lock.lock(); let st = stream; stream = nil; configuration = nil; lock.unlock()
        Self.log.notice("stream: stopCapture hadStream=\(st != nil, privacy: .public)")
        try? await st?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Skip idle / blank frames: only complete frames carry pixels.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let status = attachments.first?[.status] as? Int,
           status != SCFrameStatus.complete.rawValue { return }
        owner?.store(buffer: buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.lock(); self.stream = nil; configuration = nil; lock.unlock()
        owner?.streamStopped(error: error)
    }
}
