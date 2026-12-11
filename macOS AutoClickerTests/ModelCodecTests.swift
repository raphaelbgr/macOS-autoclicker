import XCTest

final class ModelCodecTests: XCTestCase {
    private func json(_ any: Any) -> Data { try! JSONSerialization.data(withJSONObject: any) }
    private func object<T: Encodable>(_ v: T) throws -> [String: Any] {
        let d = try JSONEncoder().encode(v)
        return try JSONSerialization.jsonObject(with: d) as! [String: Any]
    }

    func testClickActionDefaults() {
        let a = ClickAction()
        XCTAssertEqual(a.threshold, 0.85)
        XCTAssertEqual(a.durationMs, 100)
        XCTAssertEqual(a.repeatCount, 1)
        XCTAssertTrue(a.enabled)
        XCTAssertEqual(a.clickType, .single)
        XCTAssertEqual(a.actionType, .click)
        XCTAssertEqual(a.triggerType, .recognition)
        XCTAssertEqual(a.afterIndex, 1)
        XCTAssertFalse(a.isRecognitionTrigger, "no screenshot/text => not a recognition trigger")
    }

    func testClickActionDecodesEmptyObjectToDefaults() throws {
        let a = try JSONDecoder().decode(ClickAction.self, from: json([String: Any]()))
        XCTAssertEqual(a.threshold, 0.85)
        XCTAssertEqual(a.durationMs, 100)
        XCTAssertEqual(a.delayMs, 0)
        XCTAssertTrue(a.enabled)
    }

    func testClickActionFullRoundTripPreservesEveryField() throws {
        let a = ClickAction(delayMs: 250, x: 11, y: 22, endX: 33, endY: 44, clickType: .drag,
                            durationMs: 700, label: "L", threshold: 0.6, enabled: false, repeatCount: 3,
                            screenshotPath: "s.png", matchTexts: "a, b", actionType: .openApp,
                            closeMethod: .home, openMethod: .tapIcon, appName: "Maps", postDelayMs: 90,
                            triggerType: .afterTrigger, afterIndex: 4)
        let b = try JSONDecoder().decode(ClickAction.self, from: JSONEncoder().encode(a))
        var expected = a; expected.id = b.id   // id is intentionally not serialized
        XCTAssertEqual(b, expected)
    }

    func testClickActionEncodingOmitsOptionalFieldsForPlainClick() throws {
        let o = try object(ClickAction(x: 5, y: 6))
        for key in ["end_x", "end_y", "screenshot_path", "match_texts", "action_type", "close_method",
                    "open_method", "app_name", "post_delay_ms", "trigger_type", "after_index", "id"] {
            XCTAssertNil(o[key], "\(key) must be omitted for a default click")
        }
        XCTAssertEqual(o["x"] as? Int, 5)
        XCTAssertEqual(o["click_type"] as? String, "single")
    }

    func testClickActionEncodesDragEndAndTriggerOnlyWhenRelevant() throws {
        let drag = try object(ClickAction(endX: 9, endY: 8, clickType: .drag))
        XCTAssertEqual(drag["end_x"] as? Int, 9)
        XCTAssertEqual(drag["end_y"] as? Int, 8)
        let after = try object(ClickAction(triggerType: .afterTrigger, afterIndex: 2))
        XCTAssertEqual(after["trigger_type"] as? String, "after_trigger")
        XCTAssertEqual(after["after_index"] as? Int, 2)
    }

    func testLegacyTimestampMsMapsToDelayMs() throws {
        let a = try JSONDecoder().decode(ClickAction.self, from: json(["timestamp_ms": 1234, "x": 1, "y": 2]))
        XCTAssertEqual(a.delayMs, 1234)
    }

    func testClickTypeFromUnknownFallsBackToSingleAndLongPressRawValue() {
        XCTAssertEqual(ClickType.from("nonsense"), .single)
        XCTAssertEqual(ClickType.from("long_press"), .longPress)
        XCTAssertEqual(ClickType.longPress.rawValue, "long_press")
    }

    func testOCRPatternsTrimSplitAndDropEmpties() {
        var a = ClickAction()
        a.matchTexts = " Play , ,Continue,  "
        XCTAssertEqual(a.ocrPatterns, ["Play", "Continue"])
        XCTAssertTrue(a.isRecognitionTrigger)
        a.triggerType = .afterTrigger
        XCTAssertFalse(a.isRecognitionTrigger)
    }

    func testTimelineRoundTripAndPythonSchemaKeys() throws {
        let t = Timeline(name: "T", actions: [ClickAction(x: 1, y: 2, label: "one")], loop: true, loopCount: 5)
        let o = try object(t)
        XCTAssertEqual(o["name"] as? String, "T")
        XCTAssertEqual(o["loop"] as? Bool, true)
        XCTAssertEqual(o["loop_count"] as? Int, 5)
        XCTAssertEqual((o["actions"] as? [Any])?.count, 1)
        let back = try JSONDecoder().decode(Timeline.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.name, "T")
        XCTAssertEqual(back.loopCount, 5)
        XCTAssertEqual(back.actions.first?.label, "one")
    }

    func testTimelineClampsNegativeLoopCountAndDefaultsMissingKeys() throws {
        XCTAssertEqual(Timeline(name: "x", loopCount: -3).loopCount, 0)
        let t = try JSONDecoder().decode(Timeline.self, from: json(["loop_count": -7]))
        XCTAssertEqual(t.loopCount, 0)
        XCTAssertEqual(t.name, "Untitled")
        XCTAssertTrue(t.actions.isEmpty)
    }

    func testTimelineMutationsAndDerivedValues() {
        var t = Timeline(name: "m")
        t.add(ClickAction(delayMs: 100, durationMs: 50, label: "a"))
        t.add(ClickAction(delayMs: 10, durationMs: 5, label: "b", triggerType: .afterTrigger))
        XCTAssertEqual(t.totalDurationMs, 165)
        XCTAssertEqual(t.recognitionActions.map(\.label), ["a"])
        t.swap(0, 1)
        XCTAssertEqual(t.actions.map(\.label), ["b", "a"])
        t.swap(0, 9)   // out of range is a no-op
        XCTAssertEqual(t.actions.map(\.label), ["b", "a"])
        XCTAssertNil(t.remove(at: 5))
        XCTAssertEqual(t.remove(at: 0)?.label, "b")
        t.clear()
        XCTAssertTrue(t.actions.isEmpty)
    }

    func testTargetSpecRoundTripAllVariants() throws {
        let specs: [TargetSpec] = [.iphoneMirroring, .window(owner: "Safari", windowID: 42),
                                   .region(CGRect(x: -100, y: 20.5, width: 300, height: 200)), .fullScreen(7)]
        for s in specs {
            let back = try JSONDecoder().decode(TargetSpec.self, from: JSONEncoder().encode(s))
            XCTAssertEqual(back, s)
        }
        XCTAssertTrue(TargetSpec.iphoneMirroring.enablesIOSActions)
        XCTAssertFalse(TargetSpec.fullScreen(1).enablesIOSActions)
    }

    func testProjectSettingsDefaultsAndRoundTrip() throws {
        let d = try JSONDecoder().decode(ProjectSettings.self, from: json([String: Any]()))
        XCTAssertEqual(d.threshold, 0.85)
        XCTAssertEqual(d.monitorIntervalMs, 500)
        XCTAssertEqual(d.matchMethod, .ssim)
        XCTAssertEqual(d.target, .iphoneMirroring)
        let s = ProjectSettings(threshold: 0.7, monitorIntervalMs: 120, backgroundClick: true,
                                target: .region(CGRect(x: 1, y: 2, width: 3, height: 4)), matchMethod: .featurePrint)
        XCTAssertEqual(try JSONDecoder().decode(ProjectSettings.self, from: JSONEncoder().encode(s)), s)
    }

    func testLegacyTargetAppStringsDecode() throws {
        func target(_ raw: String) throws -> TargetSpec {
            try JSONDecoder().decode(ProjectSettings.self, from: json(["target_app": raw])).target
        }
        XCTAssertEqual(try target("12::iPhone Mirroring::iPhone Mirroring"), .iphoneMirroring)
        XCTAssertEqual(try target("345::Safari::Apple"), .window(owner: "Safari", windowID: 345))
        XCTAssertEqual(try target("Safari"), .window(owner: "Safari", windowID: 0))
    }
}
