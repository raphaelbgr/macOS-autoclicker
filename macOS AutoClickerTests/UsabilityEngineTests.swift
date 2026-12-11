import CoreGraphics
import XCTest

/// Round-2 engine behaviours (interval trigger, cooldown, stop conditions,
/// match area, click-target guard, status text). The engine runs against an
/// injected EngineEnvironment: no screen capture, no real clicks.
final class UsabilityEngineTests: XCTestCase {

    // MARK: helpers

    private final class ClickLog: @unchecked Sendable {
        private let lock = NSLock()
        private var _t: [Double] = []
        private var _points: [CGPoint] = []
        func add(_ p: CGPoint) { lock.lock(); _t.append(ProcessInfo.processInfo.systemUptime); _points.append(p); lock.unlock() }
        var times: [Double] { lock.lock(); defer { lock.unlock() }; return _t }
        var points: [CGPoint] { lock.lock(); defer { lock.unlock() }; return _points }
        var count: Int { times.count }
        var gaps: [Double] { let t = times; return zip(t.dropFirst(), t).map { $0 - $1 } }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func bump() { lock.lock(); n += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [EngineEvent] = []
        func add(_ e: EngineEvent) { lock.lock(); _events.append(e); lock.unlock() }
        var events: [EngineEvent] { lock.lock(); defer { lock.unlock() }; return _events }
        var statuses: [String] { events.compactMap { if case .status(let s) = $0 { return s } else { return nil } } }
        var logs: [LogEntry] { events.compactMap { if case .log(let l) = $0 { return l } else { return nil } } }
        var fired: [Int] { events.compactMap { if case .actionFired(let i, _) = $0 { return i } else { return nil } } }
        var stopReason: EngineStopReason? { events.compactMap { if case .finished(let r) = $0 { return r } else { return nil } }.first }
    }

    private var region: TargetSpec { .region(CGRect(x: -80000, y: -80000, width: 100, height: 100)) }

    private func inputs(_ actions: [ClickAction], settings: ProjectSettings? = nil, target: TargetSpec? = nil,
                        refs: [Int: CGImage] = [:]) -> EngineInputs {
        var s = settings ?? ProjectSettings(monitorIntervalMs: 50)
        s.target = target ?? region
        return EngineInputs(project: Project(name: "usability-test"), settings: s,
                            timeline: Timeline(name: "t", actions: actions), referenceImages: refs)
    }

    /// Environment with no screen and no real click; clicks go to `log`.
    private func env(_ log: ClickLog, capture: (@Sendable () -> CGImage?)? = nil, captures: Counter? = nil) -> EngineEnvironment {
        var e = EngineEnvironment.live
        e.click = { p, _ in log.add(p); return true }
        e.capture = { _, _ in captures?.bump(); return capture?() }
        return e
    }

    /// Start `engine`, wait until `.finished` or `seconds`, stop, return the events.
    private func run(_ engine: AutomationEngine, _ inp: EngineInputs, seconds: Double) async -> Sink {
        let sink = Sink()
        let stream = engine.events
        Task { for await e in stream { sink.add(e) } }
        await engine.start(inp)
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline && sink.stopReason == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        await engine.stop()
        try? await Task.sleep(nanoseconds: 100_000_000)
        return sink
    }

    // MARK: U01 interval trigger

    func testIntervalTriggerFiresAtCadenceWithoutCapturingOrAnImage() async {
        let log = ClickLog(), caps = Counter()
        let a = ClickAction(x: 10, y: 10, triggerType: .interval, intervalMs: 100)
        let sink = await run(AutomationEngine(environment: env(log, captures: caps)), inputs([a]), seconds: 1.25)
        XCTAssertGreaterThanOrEqual(log.count, 10, "expected ~12 clicks in 1.25 s, got \(log.count)")
        XCTAssertLessThanOrEqual(log.count, 14)
        XCTAssertEqual(caps.value, 0, "interval-only projects must not capture the screen")
        for g in log.gaps { XCTAssertEqual(g, 0.1, accuracy: 0.045, "gap \(g)") }
        XCTAssertEqual(sink.fired.count, log.count)
    }

    func testIntervalBelowMinimumIsClamped() async {
        let log = ClickLog()
        let a = ClickAction(triggerType: .interval, intervalMs: 1)
        _ = await run(AutomationEngine(environment: env(log)), inputs([a]), seconds: 0.6)
        XCTAssertLessThanOrEqual(log.count, 13, "1 ms interval must be clamped to the minimum, got \(log.count) clicks in 0.6 s")
        for g in log.gaps { XCTAssertGreaterThanOrEqual(g, 0.04) }
    }

    func testIntervalDoesNotApplyTheRecognitionCooldown() async {
        // 100 ms interval with the default 1 s project cooldown: still ~10 clicks/s.
        let log = ClickLog()
        let a = ClickAction(triggerType: .interval, intervalMs: 100)
        _ = await run(AutomationEngine(environment: env(log)), inputs([a], settings: ProjectSettings(monitorIntervalMs: 500)), seconds: 0.75)
        XCTAssertGreaterThanOrEqual(log.count, 6)
    }

    func testDisabledIntervalActionNeverFires() async {
        let log = ClickLog()
        let a = ClickAction(enabled: false, triggerType: .interval, intervalMs: 100)
        _ = await run(AutomationEngine(environment: env(log)), inputs([a]), seconds: 0.5)
        XCTAssertEqual(log.count, 0)
    }

    // MARK: cooldown

    private func matchingSetup() -> (ClickAction, [Int: CGImage], CGImage) {
        let ref = TestImages.pattern(200, 200, seed: 5)
        let a = ClickAction(x: 50, y: 60, label: "m", threshold: 0.9, screenshotPath: "ref.png")
        return (a, [0: ref], ref)
    }

    func testRecognitionDefaultCooldownIsOneSecond() async {
        let (a, refs, ref) = matchingSetup()
        let log = ClickLog()
        _ = await run(AutomationEngine(environment: env(log, capture: { ref })), inputs([a], refs: refs), seconds: 1.4)
        XCTAssertEqual(log.count, 2, "fire, 1 s cooldown, fire again; got \(log.count)")
        if let g = log.gaps.first { XCTAssertGreaterThanOrEqual(g, 0.95) }
    }

    func testPerActionCooldownOverridesDefault() async {
        var (a, refs, ref) = matchingSetup()
        a.cooldownMs = 200
        let log = ClickLog()
        _ = await run(AutomationEngine(environment: env(log, capture: { ref })), inputs([a], refs: refs), seconds: 1.0)
        XCTAssertGreaterThanOrEqual(log.count, 3, "200 ms cooldown should allow >=3 fires in 1 s, got \(log.count)")
        for g in log.gaps { XCTAssertGreaterThanOrEqual(g, 0.18) }
    }

    func testProjectCooldownApplies() async {
        let (a, refs, ref) = matchingSetup()
        var s = ProjectSettings(monitorIntervalMs: 50); s.cooldownMs = 300
        let log = ClickLog()
        _ = await run(AutomationEngine(environment: env(log, capture: { ref })), inputs([a], settings: s, refs: refs), seconds: 1.0)
        XCTAssertGreaterThanOrEqual(log.count, 2); XCTAssertLessThanOrEqual(log.count, 4)
        for g in log.gaps { XCTAssertGreaterThanOrEqual(g, 0.28) }
    }

    // MARK: U09 stop conditions

    func testStopAfterNFiresCompletes() async {
        let log = ClickLog()
        let a = ClickAction(triggerType: .interval, intervalMs: 60)
        var s = ProjectSettings(monitorIntervalMs: 50); s.stopAfterFires = 3
        let sink = await run(AutomationEngine(environment: env(log)), inputs([a], settings: s), seconds: 5)
        XCTAssertEqual(log.count, 3)
        guard case .completed? = sink.stopReason else { return XCTFail("expected .completed, got \(String(describing: sink.stopReason))") }
        XCTAssertTrue(sink.logs.contains { $0.message.contains("3 fires") }, "summary log missing: \(sink.logs.map(\.message))")
    }

    func testStopAfterSecondsCompletes() async {
        let log = ClickLog()
        let a = ClickAction(triggerType: .interval, intervalMs: 100)
        var s = ProjectSettings(monitorIntervalMs: 50); s.stopAfterSeconds = 1
        let t0 = Date()
        let sink = await run(AutomationEngine(environment: env(log)), inputs([a], settings: s), seconds: 5)
        let dt = Date().timeIntervalSince(t0)
        guard case .completed? = sink.stopReason else { return XCTFail("expected .completed, got \(String(describing: sink.stopReason))") }
        XCTAssertEqual(dt, 1.0, accuracy: 0.5)
        let after = log.times.filter { $0 > (log.times.first ?? 0) + 1.15 }
        XCTAssertTrue(after.isEmpty, "clicks after the time limit")
    }

    func testStopLimitsAlsoStopRecognitionRuns() async {
        var (a, refs, ref) = matchingSetup(); a.cooldownMs = 100
        var s = ProjectSettings(monitorIntervalMs: 50); s.stopAfterFires = 2
        let log = ClickLog()
        let sink = await run(AutomationEngine(environment: env(log, capture: { ref })), inputs([a], settings: s, refs: refs), seconds: 5)
        XCTAssertEqual(log.count, 2)
        guard case .completed? = sink.stopReason else { return XCTFail("expected .completed") }
    }

    // MARK: U05 match area

    func testCropRespectsMatchArea() {
        let img = TestImages.pattern(200, 100, seed: 2)
        let c = ScreenRecognizer.crop(img, to: MatchArea(x: 0.5, y: 0, width: 0.5, height: 1))
        XCTAssertEqual(c.width, 100); XCTAssertEqual(c.height, 100)
        XCTAssertEqual(ScreenRecognizer.crop(img, to: nil).width, 200)
        // a different-resolution image is cropped proportionally
        let two = TestImages.pattern(400, 200, seed: 2)
        let c2 = ScreenRecognizer.crop(two, to: MatchArea(x: 0.5, y: 0, width: 0.5, height: 1))
        XCTAssertEqual(c2.width, 200); XCTAssertEqual(c2.height, 200)
    }

    /// Reference differs from the capture everywhere EXCEPT the right half.
    private func halfSameImages() -> (ref: CGImage, cap: CGImage) {
        let ref = TestImages.draw(200, 200) { ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 20, y: 20, width: 60, height: 160))   // left: ref only
            ctx.fill(CGRect(x: 130, y: 60, width: 40, height: 80))                                                 // right: shared
        }
        let cap = TestImages.draw(200, 200) { ctx in
            ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 130, y: 60, width: 40, height: 80))
        }
        return (ref, cap)
    }

    func testMatchAreaMakesASmallRegionMatchDecisively() async {
        let (ref, cap) = halfSameImages()
        var whole = ClickAction(x: 1, y: 1, threshold: 0.95, screenshotPath: "r.png"); whole.cooldownMs = 5000
        var area = whole; area.matchArea = MatchArea(x: 0.55, y: 0.2, width: 0.4, height: 0.6)
        let l1 = ClickLog(), l2 = ClickLog()
        _ = await run(AutomationEngine(environment: env(l1, capture: { cap })), inputs([whole], refs: [0: ref]), seconds: 0.6)
        _ = await run(AutomationEngine(environment: env(l2, capture: { cap })), inputs([area], refs: [0: ref]), seconds: 0.6)
        XCTAssertEqual(l1.count, 0, "whole frame must not reach 0.95")
        XCTAssertEqual(l2.count, 1, "cropped to the shared area it must match")
    }

    // MARK: U28 status text

    func testScanningStatusUsesSingularForOneAction() async {
        let log = ClickLog()
        let sink = await run(AutomationEngine(environment: env(log)), inputs([ClickAction(label: "only")]), seconds: 0.3)
        XCTAssertTrue(sink.statuses.contains { $0.hasPrefix("Scanning 1 action") && !$0.hasPrefix("Scanning 1 actions") }, "\(sink.statuses)")
        let sink2 = await run(AutomationEngine(environment: env(log)), inputs([ClickAction(), ClickAction()]), seconds: 0.3)
        XCTAssertTrue(sink2.statuses.contains { $0.hasPrefix("Scanning 2 actions") }, "\(sink2.statuses)")
    }

    func testNoMatchStatusReportsBestScoreAndThreshold() async {
        let ref = TestImages.pattern(200, 200, seed: 1), cap = TestImages.pattern(200, 200, seed: 99)
        let a = ClickAction(x: 1, y: 1, threshold: 0.9, screenshotPath: "r.png")
        let sink = await run(AutomationEngine(environment: env(ClickLog(), capture: { cap })), inputs([a], refs: [0: ref]), seconds: 0.5)
        let line = sink.statuses.first { $0.contains("No match") }
        XCTAssertNotNil(line, "\(sink.statuses)")
        XCTAssertTrue(line?.contains("best") == true && line?.contains("90%") == true, "\(line ?? "")")
    }

    // MARK: U12 unconfigured window target

    func testUnconfiguredWindowTargetReportsAClearError() async {
        let sink = await run(AutomationEngine(environment: env(ClickLog())), inputs([ClickAction()], target: ProjectSettings().target), seconds: 3)
        guard case .error(let msg)? = sink.stopReason else { return XCTFail("expected error, got \(String(describing: sink.stopReason))") }
        XCTAssertTrue(msg.lowercased().contains("choose") || msg.lowercased().contains("pick"), msg)
    }

    // MARK: U02 click guard

    private let target = CapturedWindow(windowID: 500, ownerName: "Target", windowName: "", frame: CGRect(x: 100, y: 100, width: 300, height: 300), ownerPID: 4242, isOnScreen: true)
    private func info(_ id: CGWindowID, _ name: String, _ pid: pid_t, _ frame: CGRect, layer: Int = 0, alpha: Double = 1) -> ClickGuard.WindowInfo {
        ClickGuard.WindowInfo(windowID: id, ownerPID: pid, ownerName: name, frame: frame, layer: layer, alpha: alpha)
    }

    func testGuardEvaluate() {
        let p = CGPoint(x: 200, y: 200)
        let tw = info(500, "Target", 4242, target.frame)
        let cover = info(600, "Other", 777, CGRect(x: 150, y: 150, width: 200, height: 200))
        let mine = info(700, "Us", 31337, CGRect(x: 0, y: 0, width: 1000, height: 1000))
        let spec = TargetSpec.window(owner: "Target", windowID: 500)
        func v(_ list: [ClickGuard.WindowInfo], _ t: TargetSpec = spec) -> ClickGuard.Verdict {
            ClickGuard.evaluate(point: p, target: t, window: target, windows: list, ownPID: 31337)
        }
        XCTAssertEqual(v([tw]), .ok)
        XCTAssertEqual(v([cover, tw]), .coveredBy("Other"))
        XCTAssertEqual(v([tw, cover]), .ok, "a window BEHIND the target does not matter")
        XCTAssertEqual(v([mine, tw]), .ownApp)
        XCTAssertEqual(v([]), .notVisible)
        XCTAssertEqual(v([info(601, "Ghost", 5, cover.frame, alpha: 0), tw]), .ok, "fully transparent windows do not intercept clicks")
        XCTAssertEqual(v([info(602, "Popup", 4242, cover.frame), tw]), .ok, "same app's own popup is fine")
        // cover that does not contain the point
        XCTAssertEqual(v([info(603, "Far", 9, CGRect(x: 900, y: 900, width: 10, height: 10)), tw]), .ok)
        // region / full-screen targets: only our own app is refused
        XCTAssertEqual(v([cover], .region(CGRect(x: 0, y: 0, width: 500, height: 500))), .ok)
        XCTAssertEqual(v([mine], .region(CGRect(x: 0, y: 0, width: 500, height: 500))), .ownApp)
    }

    func testFullScreenSystemOverlaysAreIgnored() {
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        // Measured on this Mac: Dock = layer 20 display-sized, automation overlay = layer 1000 display-sized.
        XCTAssertTrue(ClickGuard.isFullScreenOverlay(frame: display, layer: 20, displays: [display]))
        XCTAssertTrue(ClickGuard.isFullScreenOverlay(frame: display, layer: 1000, displays: [display]))
        // an ordinary full-screen app window (layer 0) is a real window and stays
        XCTAssertFalse(ClickGuard.isFullScreenOverlay(frame: display, layer: 0, displays: [display]))
        // menu bar (thin, layer 24) and small floating windows stay
        XCTAssertFalse(ClickGuard.isFullScreenOverlay(frame: CGRect(x: 0, y: 0, width: 1920, height: 24), layer: 24, displays: [display]))
        XCTAssertFalse(ClickGuard.isFullScreenOverlay(frame: CGRect(x: 100, y: 100, width: 300, height: 200), layer: 3, displays: [display]))
        // on a second display, an overlay on that display is recognized too
        let d2 = CGRect(x: 1920, y: 0, width: 1280, height: 800)
        XCTAssertTrue(ClickGuard.isFullScreenOverlay(frame: d2, layer: 20, displays: [display, d2]))
    }

    private func guardEnv(_ log: ClickLog, windows: [ClickGuard.WindowInfo], raised: Counter? = nil, raiseFixes: ClickGuard.WindowInfo? = nil) -> EngineEnvironment {
        let (ref, cap) = (TestImages.pattern(200, 200, seed: 8), TestImages.pattern(200, 200, seed: 8))
        _ = ref
        var e = env(log, capture: { cap })
        let t = target
        e.resolveWindow = { _ in t }
        let state = WindowState(windows)
        e.clickGuard = ClickGuard(windowsFrontToBack: { state.get() },
                                  bringToFront: { _ in raised?.bump(); if let fix = raiseFixes { state.set([fix]) } },
                                  ownPID: 31337)
        return e
    }
    private final class WindowState: @unchecked Sendable {
        private let lock = NSLock(); private var w: [ClickGuard.WindowInfo]
        init(_ w: [ClickGuard.WindowInfo]) { self.w = w }
        func get() -> [ClickGuard.WindowInfo] { lock.lock(); defer { lock.unlock() }; return w }
        func set(_ n: [ClickGuard.WindowInfo]) { lock.lock(); w = n; lock.unlock() }
    }

    private func windowInputs() -> EngineInputs {
        let ref = TestImages.pattern(200, 200, seed: 8)
        var a = ClickAction(x: 100, y: 100, threshold: 0.9, screenshotPath: "r.png"); a.cooldownMs = 5000
        return inputs([a], target: .window(owner: "Target", windowID: 500), refs: [0: ref])
    }

    func testCoveredTargetIsNotClickedAndWarns() async {
        let log = ClickLog()
        let cover = info(600, "Other", 777, CGRect(x: 0, y: 0, width: 2000, height: 2000))
        let tw = info(500, "Target", 4242, target.frame)
        let raised = Counter()
        let sink = await run(AutomationEngine(environment: guardEnv(log, windows: [cover, tw], raised: raised)), windowInputs(), seconds: 1.5)
        XCTAssertEqual(log.count, 0, "must not click while covered")
        XCTAssertEqual(sink.fired.count, 0)
        XCTAssertGreaterThanOrEqual(raised.value, 1, "must try to bring the target to front first")
        let warn = sink.logs.first { $0.category == .warning }
        XCTAssertNotNil(warn); XCTAssertTrue(warn?.message.contains("Other") == true, warn?.message ?? "")
    }

    func testClicksWhenTargetIsOnTopWithoutRaising() async {
        let log = ClickLog(), raised = Counter()
        let tw = info(500, "Target", 4242, target.frame)
        _ = await run(AutomationEngine(environment: guardEnv(log, windows: [tw], raised: raised)), windowInputs(), seconds: 0.6)
        XCTAssertEqual(log.count, 1)
        XCTAssertEqual(raised.value, 0)
        // point = window origin + pixel / scale
        let expect = AutomationEngine.absolutePoint(x: 100, y: 100, target: .window(owner: "Target", windowID: 500), window: target)
        XCTAssertEqual(log.points.first, CGPoint(x: expect.x.rounded(), y: expect.y.rounded()))
    }

    func testRaisingTheTargetMakesTheClickHappen() async {
        let log = ClickLog(), raised = Counter()
        let cover = info(600, "Other", 777, CGRect(x: 0, y: 0, width: 2000, height: 2000))
        let tw = info(500, "Target", 4242, target.frame)
        let e = guardEnv(log, windows: [cover, tw], raised: raised, raiseFixes: tw)
        _ = await run(AutomationEngine(environment: e), windowInputs(), seconds: 1.2)
        XCTAssertEqual(log.count, 1)
        XCTAssertGreaterThanOrEqual(raised.value, 1)
    }

    func testOurOwnWindowIsNeverClicked() async {
        let log = ClickLog()
        let mine = info(700, "Us", 31337, CGRect(x: 0, y: 0, width: 2000, height: 2000))
        let tw = info(500, "Target", 4242, target.frame)
        let sink = await run(AutomationEngine(environment: guardEnv(log, windows: [mine, tw])), windowInputs(), seconds: 1.0)
        XCTAssertEqual(log.count, 0)
        XCTAssertTrue(sink.logs.contains { $0.category == .warning && $0.message.contains("own") }, "\(sink.logs.map(\.message))")
    }

    func testGuardWarningIsNotSpammedEveryTick() async {
        let log = ClickLog()
        let cover = info(600, "Other", 777, CGRect(x: 0, y: 0, width: 2000, height: 2000))
        let tw = info(500, "Target", 4242, target.frame)
        var a = ClickAction(x: 100, y: 100, triggerType: .interval, intervalMs: 50)
        a.cooldownMs = nil
        var inp = inputs([a], target: .window(owner: "Target", windowID: 500))
        inp.settings.monitorIntervalMs = 50
        let sink = await run(AutomationEngine(environment: guardEnv(log, windows: [cover, tw])), inp, seconds: 1.5)
        XCTAssertEqual(log.count, 0)
        XCTAssertLessThanOrEqual(sink.logs.filter { $0.category == .warning }.count, 2)
    }
}
