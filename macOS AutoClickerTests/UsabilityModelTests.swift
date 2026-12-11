import CoreGraphics
import XCTest

/// Round-2 model changes: interval trigger, cooldown, match area, stop
/// conditions, window default target. All must stay backward compatible.
final class UsabilityModelTests: XCTestCase {

    private func decodeAction(_ json: String) throws -> ClickAction {
        try JSONDecoder().decode(ClickAction.self, from: Data(json.utf8))
    }

    // U01 -----------------------------------------------------------------

    /// A timeline.json written by the previous release (no interval/cooldown/match-area keys).
    private let legacyTimeline = #"""
    {"name":"old","loop":true,"loop_count":3,"actions":[
      {"delay_ms":0,"x":10,"y":20,"click_type":"single","duration_ms":100,"label":"a","threshold":0.9,
       "enabled":true,"repeat_count":1,"screenshot_path":"ref.png","match_texts":"Play"},
      {"delay_ms":500,"x":1,"y":2,"click_type":"double","duration_ms":100,"label":"b","threshold":0.85,
       "enabled":true,"repeat_count":1,"trigger_type":"after_trigger","after_index":1}]}
    """#

    func testLegacyTimelineStillDecodesWithNewFieldDefaults() throws {
        let t = try JSONDecoder().decode(Timeline.self, from: Data(legacyTimeline.utf8))
        XCTAssertEqual(t.actions.count, 2)
        XCTAssertEqual(t.actions[0].triggerType, .recognition)
        XCTAssertEqual(t.actions[1].triggerType, .afterTrigger)
        for a in t.actions {
            XCTAssertNil(a.cooldownMs)
            XCTAssertNil(a.matchArea)
            XCTAssertEqual(a.intervalMs, ClickAction.defaultIntervalMs)
        }
        XCTAssertEqual(t.actions[0].threshold, 0.9)
        XCTAssertEqual(t.actions[0].matchTexts, "Play")
    }

    func testIntervalTriggerRoundTripAndKeys() throws {
        let a = ClickAction(x: 5, y: 6, label: "tick", triggerType: .interval, intervalMs: 250)
        let data = try JSONEncoder().encode(a)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["trigger_type"] as? String, "interval")
        XCTAssertEqual(obj["interval_ms"] as? Int, 250)
        let back = try JSONDecoder().decode(ClickAction.self, from: data)
        XCTAssertEqual(back.triggerType, .interval)
        XCTAssertEqual(back.intervalMs, 250)
    }

    func testOptionalKeysOmittedWhenDefault() throws {
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ClickAction())) as? [String: Any])
        XCTAssertNil(obj["interval_ms"])
        XCTAssertNil(obj["cooldown_ms"])
        XCTAssertNil(obj["match_area"])
    }

    func testIntervalIsClampedToMinimum() {
        XCTAssertEqual(ClickAction(triggerType: .interval, intervalMs: 1).effectiveIntervalMs, ClickAction.minIntervalMs)
        XCTAssertEqual(ClickAction(triggerType: .interval, intervalMs: -5).effectiveIntervalMs, ClickAction.minIntervalMs)
        XCTAssertEqual(ClickAction(triggerType: .interval, intervalMs: 1000).effectiveIntervalMs, 1000)
        XCTAssertGreaterThanOrEqual(ClickAction.minIntervalMs, 50)
    }

    func testCooldownRoundTrip() throws {
        var a = ClickAction(); a.cooldownMs = 0
        let back = try JSONDecoder().decode(ClickAction.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back.cooldownMs, 0)
    }

    func testIntervalActionsAreNotRecognitionActions() {
        let t = Timeline(name: "t", actions: [ClickAction(triggerType: .interval, intervalMs: 100), ClickAction(label: "r")])
        XCTAssertEqual(t.recognitionActions.map(\.label), ["r"])
        XCTAssertEqual(t.intervalActions.count, 1)
    }

    // U05 -----------------------------------------------------------------

    func testMatchAreaRoundTripAndClamp() throws {
        var a = ClickAction(); a.matchArea = MatchArea(x: 0.5, y: 0.25, width: 0.5, height: 0.5)
        let back = try JSONDecoder().decode(ClickAction.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back.matchArea, a.matchArea)
        let c = MatchArea(x: -1, y: 0.9, width: 5, height: 5).clamped
        XCTAssertEqual(c.x, 0); XCTAssertEqual(c.y, 0.9, accuracy: 1e-9)
        XCTAssertEqual(c.width, 1, accuracy: 1e-9); XCTAssertEqual(c.height, 0.1, accuracy: 1e-9)
    }

    func testMatchAreaPixelRect() {
        let r = MatchArea(x: 0.5, y: 0.25, width: 0.25, height: 0.5).pixelRect(width: 200, height: 100)
        XCTAssertEqual(r, CGRect(x: 100, y: 25, width: 50, height: 50))
        // degenerate area still yields at least a 1x1 rect
        let tiny = MatchArea(x: 0.5, y: 0.5, width: 0, height: 0).pixelRect(width: 200, height: 100)
        XCTAssertGreaterThanOrEqual(tiny.width, 1); XCTAssertGreaterThanOrEqual(tiny.height, 1)
    }

    // U09 / U01 settings ---------------------------------------------------

    func testSettingsStopAndCooldownDefaultsAndRoundTrip() throws {
        let d = ProjectSettings()
        XCTAssertNil(d.stopAfterFires); XCTAssertNil(d.stopAfterSeconds)
        XCTAssertEqual(d.cooldownMs, ProjectSettings.defaultCooldownMs)
        XCTAssertEqual(ProjectSettings.defaultCooldownMs, 1000)
        var s = ProjectSettings(); s.stopAfterFires = 5; s.stopAfterSeconds = 30; s.cooldownMs = 250
        let back = try JSONDecoder().decode(ProjectSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(d)) as? [String: Any])
        XCTAssertNil(obj["stop_after_fires"]); XCTAssertNil(obj["stop_after_seconds"]); XCTAssertNil(obj["cooldown_ms"])
    }

    // U12 / D19 ----------------------------------------------------------

    func testNewSettingsDefaultToWindowTarget() {
        let t = ProjectSettings().target
        guard case .window(let owner, let id) = t else { return XCTFail("default target should be .window, got \(t)") }
        XCTAssertEqual(owner, ""); XCTAssertEqual(id, 0)
        XCTAssertTrue(t.isUnconfigured)
        XCTAssertFalse(t.enablesIOSActions)
        XCTAssertFalse(t.displayName.isEmpty)
        XCTAssertFalse(TargetSpec.window(owner: "Safari", windowID: 0).isUnconfigured)
        XCTAssertFalse(TargetSpec.iphoneMirroring.isUnconfigured)
    }

    func testOldSettingsFilesKeepTheirTarget() throws {
        let iphone = #"{"threshold":0.8,"monitor_interval_ms":300,"target":{"kind":"iphone_mirroring"}}"#
        XCTAssertEqual(try JSONDecoder().decode(ProjectSettings.self, from: Data(iphone.utf8)).target, .iphoneMirroring)
        // no target key at all (very old file) keeps decoding to iPhone Mirroring, as before
        XCTAssertEqual(try JSONDecoder().decode(ProjectSettings.self, from: Data("{}".utf8)).target, .iphoneMirroring)
        let win = #"{"target":{"kind":"window","owner":"Safari","windowID":7}}"#
        XCTAssertEqual(try JSONDecoder().decode(ProjectSettings.self, from: Data(win.utf8)).target, .window(owner: "Safari", windowID: 7))
    }
}
