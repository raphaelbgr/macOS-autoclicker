import CoreGraphics
import XCTest

/// Engine lifecycle without the screen: a region target far outside every
/// display never produces a usable capture, so the loop just idles and
/// emits events (capture-failed status or empty matchUpdates).
final class EngineLifecycleTests: XCTestCase {

    private func inputs(target: TargetSpec, actions: [ClickAction] = []) -> EngineInputs {
        EngineInputs(project: Project(name: "engine-test"),
                     settings: ProjectSettings(monitorIntervalMs: 50, target: target),
                     timeline: Timeline(name: "t", actions: actions),
                     referenceImages: [:])
    }

    private var idleRegion: TargetSpec { .region(CGRect(x: -80000, y: -80000, width: 100, height: 100)) }

    private final class Sink: @unchecked Sendable {
        private let lock = NSLock()
        private var _events: [EngineEvent] = []
        private var _ended = false
        func add(_ e: EngineEvent) { lock.lock(); _events.append(e); lock.unlock() }
        func end() { lock.lock(); _ended = true; lock.unlock() }
        var events: [EngineEvent] { lock.lock(); defer { lock.unlock() }; return _events }
        var ended: Bool { lock.lock(); defer { lock.unlock() }; return _ended }
    }

    /// Drain `stream` into a sink in the background; the caller inspects it later.
    private func drain(_ stream: AsyncStream<EngineEvent>) -> Sink {
        let sink = Sink()
        Task { for await e in stream { sink.add(e) }; sink.end() }
        return sink
    }

    /// Collect events from `stream` for up to `seconds`, returning early after `stopAfter` events.
    private func collect(_ stream: AsyncStream<EngineEvent>, seconds: Double, stopAfter: Int = Int.max) async -> (events: [EngineEvent], ended: Bool) {
        let sink = drain(stream)
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline && !sink.ended && sink.events.count < stopAfter {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return (sink.events, sink.ended)
    }

    private func statusTexts(_ events: [EngineEvent]) -> [String] {
        events.compactMap { if case .status(let s) = $0 { return s } else { return nil } }
    }

    private func isFinished(_ e: EngineEvent) -> Bool { if case .finished = e { return true }; return false }

    func testMissingWindowTargetFinishesWithError() async {
        let engine = AutomationEngine()
        let stream = engine.events
        await engine.start(inputs(target: .window(owner: "NoSuchApp-\(UUID().uuidString)", windowID: 0)))
        let (events, _) = await collect(stream, seconds: 15, stopAfter: 2)
        let finished = events.compactMap { e -> EngineStopReason? in if case .finished(let r) = e { return r } else { return nil } }
        guard case .error(let msg)? = finished.first else { return XCTFail("expected finished(.error), got \(events.count) events") }
        XCTAssertEqual(msg, "Target window not found")
        await engine.stop()
    }

    func testStopEmitsFinishedUserStopped() async {
        let engine = AutomationEngine()
        let stream = engine.events
        await engine.start(inputs(target: idleRegion))
        try? await Task.sleep(nanoseconds: 300_000_000)
        let running = await engine.isRunning()
        XCTAssertTrue(running)
        await engine.stop()
        let stopped = await engine.isRunning()
        XCTAssertFalse(stopped)
        var sawFinished = false
        let deadline = Date().addingTimeInterval(5)
        for await e in stream {
            if case .finished(.userStopped) = e { sawFinished = true; break }
            if Date() > deadline { break }
        }
        XCTAssertTrue(sawFinished)
    }

    func testSupersededRunDoesNotEmitFinishedOrCloseTheNewRunsStream() async {
        let engine = AutomationEngine()
        _ = engine.events
        await engine.start(inputs(target: idleRegion))
        try? await Task.sleep(nanoseconds: 300_000_000)

        // Project switch: new subscription, then restart while run #1 is still alive.
        // Run #2 is identifiable by its "Scanning 2 actions" status line.
        let stream2 = engine.events
        let sink = drain(stream2)
        await engine.start(inputs(target: idleRegion, actions: [ClickAction(label: "a"), ClickAction(label: "b")]))

        // Let run #1 exit and run #2 spin up and tick for a while.
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        let events = sink.events
        let afterScanning = events.drop(while: { if case .status(let s) = $0 { return !s.contains("Scanning 2") }; return true })
        XCTAssertTrue(statusTexts(events).contains { $0.contains("Scanning 2") }, "run #2 never announced itself; events: \(events.count)")
        XCTAssertGreaterThanOrEqual(afterScanning.count, 4, "run #2's events stopped flowing (stream closed by run #1's exit?) ended=\(sink.ended)")
        XCTAssertFalse(sink.ended, "the superseded run closed the new run's event stream")
        XCTAssertFalse(events.contains(where: isFinished), "stale .finished from the superseded run reached the new subscriber")
        await engine.stop()
    }

    func testStartClearsStaleFeaturePrintReferenceCache() async {
        // Same action id, reference image re-captured between runs: the new run
        // must embed the NEW reference, not reuse the previous run's.
        let id = UUID()
        let refA = TestImages.pattern(200, 200, seed: 3)
        let refB = TestImages.pattern(200, 200, seed: 77)
        _ = ScreenRecognizer.matchFeaturePrint(capture: refA, reference: refA, threshold: 0.9, cacheKey: id)
        let engine = AutomationEngine()
        await engine.start(inputs(target: idleRegion))
        await engine.stop()
        let r = ScreenRecognizer.matchFeaturePrint(capture: refB, reference: refB, threshold: 0.9, cacheKey: id)
        XCTAssertEqual(r.similarity, 1.0, accuracy: 0.001)
    }
}
