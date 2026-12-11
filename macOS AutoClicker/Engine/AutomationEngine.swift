//
//  AutomationEngine.swift
//  macOS AutoClicker
//
//  The main automation loop. Replaces main_window.py:_automation_loop.
//
//  Lifecycle:
//    1. start(project) — spawns a background Task running the loop
//    2. each tick: capture → match all recognition actions → best wins →
//       fire (respecting delay) → cooldown (per action / project, default 1 s)
//       → fire any due after-trigger actions → throttle by monitorIntervalMs.
//       Interval actions fire on their own fixed schedule, without capture.
//    3. stop() — cancels the Task + long-press/swipe cancellations
//
//  State is published via AsyncStream<EngineEvent> so the UI can render
//  live match percentages, fired actions, and log entries without polling.
//

import AppKit
import CoreGraphics
import Foundation

/// One observable event the UI can react to.
enum EngineEvent: Sendable {
    /// Per-action similarity scores for the current tick + which index (if any) matched.
    case matchUpdate(scores: [(index: Int, similarity: Double)], bestIndex: Int?)
    /// A status line ("Scanning 6 actions…").
    case status(String)
    /// An action fired — index + reason.
    case actionFired(index: Int, reason: String)
    /// Engine finished (stopped, completed, or errored).
    case finished(EngineStopReason)
    /// Log entry (mirrors AppLogger but engine-side).
    case log(LogEntry)
}

enum EngineStopReason: Sendable {
    case userStopped
    case completed      // non-loop timeline finished all passes
    case error(String)
}

/// Thread-safe holder for the AsyncStream continuation. Lets the engine
/// expose `events` as a nonisolated property so callers on any actor
/// (including the main actor) can subscribe without crossing isolation.
private final class ContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<EngineEvent>.Continuation?

    func set(_ cont: AsyncStream<EngineEvent>.Continuation) {
        lock.lock(); defer { lock.unlock() }
        continuation = cont
    }
    func yield(_ event: EngineEvent) {
        lock.lock(); defer { lock.unlock() }
        continuation?.yield(event)
    }
    func finish() {
        lock.lock(); defer { lock.unlock() }
        continuation?.finish()
        continuation = nil
    }
}

/// Inputs the engine needs. Held by value, snapshot at start().
struct EngineInputs: Sendable {
    let project: Project
    var settings: ProjectSettings
    var timeline: Timeline
    /// Loaded action reference images (CGImage per index that has a screenshot).
    /// Indexes missing an image or whose image fails to load are skipped.
    var referenceImages: [Int: CGImage]
}

/// Everything the engine reaches outside itself for: the window server, the
/// screen, the mouse. `.live` is the real thing; tests and harnesses swap parts.
struct EngineEnvironment: Sendable {
    var resolveWindow: @Sendable (TargetSpec) -> CapturedWindow?
    var capture: @Sendable (TargetSpec, CapturedWindow?) -> CGImage?
    /// Replaces the real mouse click (point in global screen points). nil = post real events.
    var click: (@Sendable (_ point: CGPoint, _ action: ClickAction) -> Bool)?
    var clickGuard: ClickGuard

    static let live = EngineEnvironment(
        resolveWindow: { ScreenCapture.resolveWindow(for: $0) },
        capture: { ScreenCapture.capture(for: $0, resolvedWindow: $1) },
        click: nil,
        clickGuard: .live
    )
}

/// The loop. An actor isolates its mutable state (the running Task,
/// cancellation flag, latest window resolution).
actor AutomationEngine {

    private var task: Task<Void, Never>?
    private let cancellation = TaskCancellation()
    private var currentInputs: EngineInputs?
    private let environment: EngineEnvironment

    /// Recognition scans never run closer together than this, whatever the cooldown.
    private static let minScanGapMs = 50

    init(environment: EngineEnvironment = .live) {
        self.environment = environment
    }

    // The continuation is captured at first subscription; subsequent
    // emissions go through it. We hold it as a nonisolated `let` constant
    // so callers can subscribe from any actor (e.g. the main actor) without
    // crossing isolation boundaries.
    private let continuationBox = ContinuationBox()

    /// Live stream of events. UI subscribes via `for await event in events`.
    /// Nonisolated so the main-actor AppState can grab it directly.
    nonisolated var events: AsyncStream<EngineEvent> {
        AsyncStream { continuation in
            continuationBox.set(continuation)
        }
    }

    // MARK: - Lifecycle

    /// Monotonic run counter. Every start bumps it; a loop's terminal
    /// emissions are suppressed unless it is still the CURRENT generation, so
    /// a superseded run can never flip the UI of the run that replaced it.
    private var generation = 0

    func start(_ inputs: EngineInputs) {
        if task != nil {
            // Silently retire the old run — no .finished emission here; the
            // generation guard keeps its exit events from reaching the UI.
            cancellation.cancel()
            task?.cancel()
            task = nil
        }
        generation += 1
        let gen = generation
        // Reference embeddings are cached by action id; the action's screenshot
        // may have been re-captured since the last run.
        ScreenRecognizer.clearCache()
        cancellation.reset()
        currentInputs = inputs
        lastGuardWarning = ""
        task = Task { [weak self] in
            await self?.runLoop(inputs: inputs, generation: gen)
        }
    }

    func stop() {
        cancellation.cancel()
        task?.cancel()
        task = nil
        // The loop's own exit path emits .finished for the current
        // generation; emit here too in case the loop is wedged mid-await.
        emit(.finished(.userStopped))
    }

    func isRunning() -> Bool { task != nil }

    // MARK: - Loop

    private func runLoop(inputs: EngineInputs, generation: Int) async {
        let settings = inputs.settings
        if settings.target.isUnconfigured {
            if generation == self.generation {
                emit(.status("⚠️ Choose a target window first"))
                emit(.finished(.error("Choose a target window first")))
            }
            return
        }
        guard let resolvedWindow = resolveTargetWindow(inputs: inputs) else {
            if generation == self.generation {
                emit(.status("⚠️ Target window not found"))
                emit(.finished(.error("Target window not found")))
            }
            return
        }

        let actions = inputs.timeline.actions
        let recognitionCount = inputs.timeline.recognitionActions.count
        let intervalIdx = actions.indices.filter { actions[$0].enabled && actions[$0].triggerType == .interval }
        // Interval-only projects need no screenshot, so they never capture the screen.
        let scanning = intervalIdx.isEmpty
            || actions.contains { $0.enabled && $0.triggerType == .recognition }

        emit(.log(LogEntry("Started automation", category: .timelineStart)))
        if scanning {
            emit(.status("Scanning \(recognitionCount) \(recognitionCount == 1 ? "action" : "actions")…"))
        } else {
            let n = intervalIdx.count
            emit(.status("Running \(n) interval \(n == 1 ? "action" : "actions")…"))
        }

        // Stop conditions (nil or <= 0 = never).
        let maxFires = settings.stopAfterFires.flatMap { $0 > 0 ? $0 : nil }
        let runStart = Self.uptime()
        let stopAtTime = settings.stopAfterSeconds.flatMap { $0 > 0 ? runStart + Double($0) : nil }
        var fires = 0
        var stopReason: EngineStopReason = .userStopped
        var stopWhy = ""

        var nextScanAt = runStart
        var nextDue: [Int: Double] = [:]
        for i in intervalIdx { nextDue[i] = runStart }   // first interval click is immediate
        var lastNoMatchLog = -1000.0

        run: while !Task.isCancelled && !cancellation.isCancelled {
            if let limit = stopAtTime, Self.uptime() >= limit {
                stopReason = .completed; stopWhy = "time limit \(settings.stopAfterSeconds ?? 0) s"
                break run
            }

            // 1. Recognition scan (capture → match → fire).
            if scanning && Self.uptime() >= nextScanAt {
                let scan = scanOnce(inputs: inputs, window: resolvedWindow, lastNoMatchLog: &lastNoMatchLog)
                if let idx = scan.fireIndex {
                    let action = actions[idx]
                    if action.delayMs > 0 {
                        await sleepInterruptible(TimeInterval(action.delayMs) / 1000.0)
                        if Task.isCancelled || cancellation.isCancelled { break run }
                    }
                    if await fire(idx, reason: scan.reason, inputs: inputs, window: resolvedWindow) { fires += 1 }
                    // Cooldown: per-action override, else the project's (default 1 s, as before).
                    let cooldownMs = max(action.cooldownMs ?? settings.cooldownMs, Self.minScanGapMs)
                    nextScanAt = Self.uptime() + Double(cooldownMs) / 1000.0
                } else {
                    nextScanAt = Self.uptime() + Double(max(settings.monitorIntervalMs, 10)) / 1000.0
                }
                if let n = maxFires, fires >= n {
                    stopReason = .completed; stopWhy = "stop after \(n) \(n == 1 ? "fire" : "fires")"
                    break run
                }
            }

            // 2. Fixed-interval actions. No cooldown: the interval is the cadence.
            for i in intervalIdx {
                if Task.isCancelled || cancellation.isCancelled { break run }
                guard let due = nextDue[i], Self.uptime() >= due else { continue }
                let a = actions[i]
                if await fire(i, reason: "Every \(a.effectiveIntervalMs) ms", inputs: inputs, window: resolvedWindow) {
                    fires += 1
                }
                // Fixed rate: keep the phase, skip slots that were missed while busy,
                // but never schedule the next click closer than 90% of the period to
                // this one — a late click must not be followed by a burst.
                let period = Double(a.effectiveIntervalMs) / 1000.0
                var next = due + period
                let after = Self.uptime()
                while next <= after { next += period }
                nextDue[i] = max(next, after + period * 0.9)
                if let n = maxFires, fires >= n {
                    stopReason = .completed; stopWhy = "stop after \(n) \(n == 1 ? "fire" : "fires")"
                    break run
                }
            }

            // 3. Sleep until the earliest thing that needs attention.
            var wake = Double.greatestFiniteMagnitude
            if scanning { wake = min(wake, nextScanAt) }
            for due in nextDue.values { wake = min(wake, due) }
            if let limit = stopAtTime { wake = min(wake, limit) }
            await sleepUntil(wake)
        }

        // Only the CURRENT run may announce a stop — a run superseded by a
        // newer start exits silently so it can't flip the new run's UI state.
        if generation == self.generation {
            if case .completed = stopReason {
                let elapsed = Self.uptime() - runStart
                let summary = "Completed: \(fires) \(fires == 1 ? "fire" : "fires") in "
                    + String(format: "%.1f", elapsed) + " s (\(stopWhy))"
                emit(.log(LogEntry(summary, category: .timelineStop)))
                emit(.status(summary))
                task = nil
            } else {
                emit(.log(LogEntry("Stopped automation", category: .timelineStop)))
            }
            emit(.finished(stopReason))
            // A superseded run must not close the stream the newer run is
            // using (the shared box now holds the NEW subscriber's continuation).
            continuationBox.finish()
        }
    }

    // MARK: - One recognition pass

    private struct ScanResult {
        var fireIndex: Int?
        var reason: String
    }

    /// Capture, compare every enabled recognition action, publish scores and a
    /// status line, and return the best match (if any).
    private func scanOnce(inputs: EngineInputs, window: CapturedWindow, lastNoMatchLog: inout Double) -> ScanResult {
        let actions = inputs.timeline.actions
        guard let capture = environment.capture(inputs.settings.target, window) else {
            emit(.status("⚠️ Capture failed"))
            return ScanResult(fireIndex: nil, reason: "")
        }

        var scores: [(index: Int, similarity: Double)] = []
        var bestIdx: Int? = nil
        var bestSim: Double = 0
        var bestReason: String = ""
        // Closest miss, for the "No match" status (U28).
        var nearest: (sim: Double, threshold: Double)? = nil

        for (i, action) in actions.enumerated() where action.enabled && action.triggerType == .recognition {
            var sim: Double = 0
            // Optional match area: crop BOTH sides so a small button decides the score.
            let cap = ScreenRecognizer.crop(capture, to: action.matchArea)

            // Screenshot match (featurePrint or SSIM).
            if !action.screenshotPath.isEmpty,
               let ref = inputs.referenceImages[i] {
                let refImg = ScreenRecognizer.crop(ref, to: action.matchArea)
                let r: MatchResult
                switch inputs.settings.matchMethod {
                case .featurePrint:
                    r = ScreenRecognizer.matchFeaturePrint(
                        capture: cap, reference: refImg,
                        threshold: action.threshold,
                        cacheKey: action.id
                    )
                case .ssim:
                    r = ScreenRecognizer.matchSSIM(
                        capture: cap, reference: refImg,
                        threshold: action.threshold
                    )
                }
                sim = max(sim, r.similarity)
            }

            // OCR fallback — only counts if no screenshot or it didn't clear threshold.
            var reasonForThis = ""
            if sim < action.threshold && !action.ocrPatterns.isEmpty {
                let (matched, pattern, _) = OCRMatcher.textMatchesAny(in: cap, patterns: action.ocrPatterns)
                if matched, let pattern {
                    sim = max(sim, action.threshold)
                    reasonForThis = "OCR: \(pattern)"
                }
            }

            scores.append((index: i, similarity: sim))
            if !action.screenshotPath.isEmpty || !action.ocrPatterns.isEmpty {
                if nearest == nil || sim > nearest!.sim { nearest = (sim, action.threshold) }
            }
            if sim >= action.threshold && sim > bestSim {
                bestSim = sim; bestIdx = i
                bestReason = reasonForThis.isEmpty ? "Match \(Int(sim * 100))%" : reasonForThis
            }
        }

        emit(.matchUpdate(scores: scores, bestIndex: bestIdx))

        if let idx = bestIdx, idx < actions.count {
            return ScanResult(fireIndex: idx, reason: bestReason)
        }
        if let n = nearest {
            let msg = "No match — best \(Int((n.sim * 100).rounded()))% (needs \(Int((n.threshold * 100).rounded()))%)"
            emit(.status(msg))
            let now = Self.uptime()
            if now - lastNoMatchLog >= 10 {
                lastNoMatchLog = now
                emit(.log(LogEntry(msg, category: .screenMismatch)))
            }
        }
        return ScanResult(fireIndex: nil, reason: "")
    }

    // MARK: - Firing

    /// Run one action and then its after-trigger followers. Returns false when
    /// the action did not execute (e.g. the click guard refused), in which case
    /// nothing is announced and no follower runs.
    private func fire(_ idx: Int, reason: String, inputs: EngineInputs, window: CapturedWindow) async -> Bool {
        let actions = inputs.timeline.actions
        guard await executeAction(actions[idx], inputs: inputs, window: window, reason: reason) else { return false }
        emit(.actionFired(index: idx, reason: reason))

        // Chained actions: any enabled after_trigger action whose
        // afterIndex (1-based) points at an action that just fired runs
        // next, honoring its own delayMs. Chains cascade; the fired set
        // guards against cycles.
        var firedIndices: Set<Int> = [idx]
        var chainQueue: [Int] = [idx]
        while let parent = chainQueue.first {
            chainQueue.removeFirst()
            for (j, follower) in actions.enumerated()
            where follower.enabled
                && follower.triggerType == .afterTrigger
                && follower.afterIndex == parent + 1
                && !firedIndices.contains(j) {
                if Task.isCancelled || cancellation.isCancelled { return true }
                if follower.delayMs > 0 {
                    await sleepInterruptible(TimeInterval(follower.delayMs) / 1000.0)
                    if Task.isCancelled || cancellation.isCancelled { return true }
                }
                let why = "After action #\(parent + 1)"
                guard await executeAction(follower, inputs: inputs, window: window, reason: why) else { continue }
                emit(.actionFired(index: j, reason: why))
                firedIndices.insert(j)
                chainQueue.append(j)
            }
        }
        return true
    }

    // MARK: - Action execution

    private var lastGuardWarning = ""
    private var lastGuardWarningAt = -1000.0

    /// Ask the click guard whether `point` lands on the target; raise the target
    /// first if needed. Logs one warning per distinct problem (repeats at most every 5 s).
    private func clickAllowed(at point: CGPoint, inputs: EngineInputs, window: CapturedWindow) async -> Bool {
        let target = inputs.settings.target
        let verdict = await environment.clickGuard.prepare(point: point, target: target, window: window)
        let text: String
        switch verdict {
        case .ok:
            lastGuardWarning = ""
            return true
        case .coveredBy(let name):
            text = "Click skipped: \"\(name)\" is covering \"\(target.displayName)\" at (\(Int(point.x)), \(Int(point.y))). Bring the target window to the front."
        case .ownApp:
            text = "Click skipped: the click point is covered by this app's own window."
        case .notVisible:
            text = "Click skipped: \"\(target.displayName)\" is not visible at (\(Int(point.x)), \(Int(point.y))) (hidden, minimized or moved)."
        }
        let now = Self.uptime()
        if text != lastGuardWarning || now - lastGuardWarningAt >= 5 {
            lastGuardWarning = text
            lastGuardWarningAt = now
            emit(.log(LogEntry(text, category: .warning)))
        }
        return false
    }

    /// Returns false when the action was skipped (click guard).
    private func executeAction(_ action: ClickAction, inputs: EngineInputs, window: CapturedWindow, reason: String) async -> Bool {
        switch action.actionType {
        case .click:
            // Convert capture-pixel → absolute screen points.
            let start = Self.absolutePoint(x: action.x, y: action.y, target: inputs.settings.target, window: window)
            let end = Self.absolutePoint(x: action.endX, y: action.endY, target: inputs.settings.target, window: window)
            let startR = CGPoint(x: start.x.rounded(), y: start.y.rounded())
            // Never click blind: the target must be topmost at the point (U02).
            guard await clickAllowed(at: startR, inputs: inputs, window: window) else { return false }
            emit(.log(LogEntry("Fired: \(action.label.isEmpty ? "#\(action.id)" : action.label)", category: .clickExecuted, details: reason)))
            // Background ("ghost click") mode + repeat count.
            let executor = ClickExecutor()
            for _ in 0..<max(1, action.repeatCount) {
                if let override = environment.click {
                    _ = override(startR, action)
                } else {
                    _ = executor.clickAtAbsolute(
                        Int(startR.x), Int(startR.y),
                        type: action.clickType,
                        durationMs: action.durationMs,
                        background: inputs.settings.backgroundClick,
                        cancellation: cancellation,
                        endX: Int(end.x.rounded()),
                        endY: Int(end.y.rounded())
                    )
                }
                if action.repeatCount > 1 { await sleepInterruptible(0.05) }
            }
            return true

        case .closeApp, .openApp:
            emit(.log(LogEntry("Fired: \(action.label.isEmpty ? "#\(action.id)" : action.label)", category: .clickExecuted, details: reason)))
            // Only meaningful for iPhone Mirroring.
            await performAppAction(action, inputs: inputs, window: window)
            return true
        }
    }

    /// close_app / open_app actions (iPhone Mirroring preset only).
    private func performAppAction(_ action: ClickAction, inputs: EngineInputs, window: CapturedWindow) async {
        guard inputs.settings.target.enablesIOSActions else {
            emit(.log(LogEntry("Skipping app action — target isn't iPhone Mirroring", category: .warning)))
            return
        }
        switch action.actionType {
        case .closeApp:
            switch action.closeMethod {
            case .forceQuit:
                // Open App Switcher, swipe up the current app, return home.
                _ = IPhoneMirroringController.sendCommand(.appSwitcher)
                await sleepInterruptible(0.8)
                let cx = Int(window.frame.midX)
                let cy = Int(window.frame.midY)
                let endY = Int(window.frame.minY)
                let executor = ClickExecutor()
                _ = executor.swipe(
                    from: CGPoint(x: cx, y: cy),
                    to: CGPoint(x: cx, y: endY),
                    durationMs: 400,
                    cancellation: cancellation
                )
                await sleepInterruptible(0.4)
                _ = IPhoneMirroringController.sendCommand(.home)
            case .home:
                _ = IPhoneMirroringController.sendCommand(.home)
            }
        case .openApp:
            switch action.openMethod {
            case .spotlight:
                _ = IPhoneMirroringController.sendCommand(.spotlight)
                await sleepInterruptible(0.5)
                _ = IPhoneMirroringController.typeText(action.appName, pressReturn: true)
            case .tapIcon:
                let p = Self.absolutePoint(x: action.x, y: action.y, target: inputs.settings.target, window: window)
                let pr = CGPoint(x: p.x.rounded(), y: p.y.rounded())
                if await clickAllowed(at: pr, inputs: inputs, window: window) {
                    _ = ClickExecutor().clickAtAbsolute(Int(pr.x), Int(pr.y), type: .single, cancellation: cancellation)
                }
            }
        case .click:
            break  // unreachable
        }
        if action.postDelayMs > 0 {
            await sleepInterruptible(TimeInterval(action.postDelayMs) / 1000.0)
        }
    }

    // MARK: - Coordinate mapping

    /// Maps a point in capture-image pixel space (how action x/y are stored,
    /// see docs/permissions-and-signing.md) to absolute global screen points:
    /// capture origin + pixel / backing scale.
    nonisolated static func absolutePoint(x: Int, y: Int, target: TargetSpec, window: CapturedWindow) -> CGPoint {
        absolutePoint(x: x, y: y, origin: captureOrigin(target: target, window: window),
                      scale: captureScale(target: target, window: window))
    }

    /// Pure core of the mapping, so multi-display / Retina cases are testable.
    nonisolated static func absolutePoint(x: Int, y: Int, origin: CGPoint, scale: CGFloat) -> CGPoint {
        let s = scale > 0 ? scale : 1
        return CGPoint(x: origin.x + CGFloat(x) / s, y: origin.y + CGFloat(y) / s)
    }

    /// Global top-left of the captured image: the window's frame, the region's
    /// rect, or the display's bounds.
    nonisolated static func captureOrigin(target: TargetSpec, window: CapturedWindow) -> CGPoint {
        switch target {
        case .iphoneMirroring, .window: return window.frame.origin
        case .region(let rect):         return rect.origin
        case .fullScreen(let did):      return CGDisplayBounds(did).origin
        }
    }

    /// Pixels per point of the display the capture came from.
    nonisolated static func captureScale(target: TargetSpec, window: CapturedWindow) -> CGFloat {
        switch target {
        case .iphoneMirroring, .window: return backingScale(containing: window.frame)
        case .region(let rect):         return backingScale(containing: rect)
        case .fullScreen(let did):      return displayScale(did)
        }
    }

    /// Backing scale of the display holding the centre of `rect` (main display if none).
    nonisolated static func backingScale(containing rect: CGRect) -> CGFloat {
        var did: CGDirectDisplayID = 0
        var count: UInt32 = 0
        CGGetDisplaysWithPoint(CGPoint(x: rect.midX, y: rect.midY), 1, &did, &count)
        return displayScale(count > 0 ? did : CGMainDisplayID())
    }

    /// Pixels per point: native pixel width / point width of the display's current mode.
    nonisolated static func displayScale(_ did: CGDirectDisplayID) -> CGFloat {
        guard let mode = CGDisplayCopyDisplayMode(did), mode.width > 0 else { return 1 }
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    // MARK: - Helpers

    /// Resolve the target window once at start; the Python app did this per-tick
    /// but the cost of window enumeration is the bottleneck, so caching is a win.
    /// Re-resolves on a cold path if the window goes away.
    private func resolveTargetWindow(inputs: EngineInputs) -> CapturedWindow? {
        // For region/fullScreen there is no window to resolve.
        switch inputs.settings.target {
        case .region, .fullScreen:
            // Sentinel representing "no window" — capture path handles it.
            return CapturedWindow(
                windowID: 0, ownerName: "[Entire Screen]", windowName: "",
                frame: .zero, ownerPID: 0, isOnScreen: true
            )
        case .iphoneMirroring, .window:
            return environment.resolveWindow(inputs.settings.target)
        }
    }

    private func emit(_ event: EngineEvent) {
        continuationBox.yield(event)
    }

    /// Monotonic seconds (not affected by wall-clock changes or sleep).
    private nonisolated static func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

    /// Sleep until the monotonic `deadline`, waking every 20 ms to honor
    /// cancellation. Deadline-based, so repeated waits do not drift.
    private func sleepUntil(_ deadline: Double) async {
        while true {
            if Task.isCancelled || cancellation.isCancelled { return }
            let remaining = deadline - Self.uptime()
            if remaining <= 0 { return }
            try? await Task.sleep(nanoseconds: UInt64(min(remaining, 0.02) * 1_000_000_000))
        }
    }

    /// Sleep that's interruptible by both Task.cancel() and our cancellation handle.
    private func sleepInterruptible(_ seconds: TimeInterval) async {
        await sleepUntil(Self.uptime() + seconds)
    }
}
