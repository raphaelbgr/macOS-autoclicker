import CoreGraphics
import XCTest

/// The system-picker capture session: what needs a (re)pick, what a dead
/// stream does, and the pixel math for regions and resizes. The system picker
/// and SCStream themselves cannot run in a unit test; the real run is the
/// Release-MAS end-to-end check (.planning/picker-2026-12/GATES.md, P5).
final class PickerSessionTests: XCTestCase {

    private let calculator = PickedContent(
        kind: .window, windowID: 4242, ownerName: "Calculator", ownerPID: 100, title: "Calculator",
        displayID: 0, contentRect: CGRect(x: 100, y: 100, width: 300, height: 400), pointPixelScale: 2)

    private let mainDisplay = PickedContent(
        kind: .display, windowID: 0, ownerName: "", ownerPID: 0, title: "",
        displayID: 7, contentRect: CGRect(x: 0, y: 0, width: 1920, height: 1080), pointPixelScale: 2)

    private func targetGone() -> NSError {
        NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: PickerCapture.targetGoneCode,
                userInfo: [NSLocalizedDescriptionKey: "Stream stopped"])
    }

    // MARK: - Needs picking

    func testSavedTargetWithoutLiveSelectionNeedsPicking() throws {
        try XCTSkipUnless(PickerCapture.pickerAvailable, "macOS 13 has no system picker")
        let session = PickerCapture()
        XCTAssertNil(session.picked)
        XCTAssertTrue(session.needsPicking(for: .window(owner: "Calculator", windowID: 4242)),
                      "a saved window with no pick in this launch must ask for a pick")
        XCTAssertTrue(session.needsPicking(for: .iphoneMirroring))
        XCTAssertTrue(session.needsPicking(for: .region(CGRect(x: 10, y: 10, width: 50, height: 50))))
        XCTAssertTrue(session.needsPicking(for: .fullScreen(7)))
        XCTAssertTrue(session.needsPicking(for: .window(owner: "", windowID: 0)), "an unchosen window needs a pick")
        XCTAssertNil(session.window(for: .window(owner: "Calculator", windowID: 4242)))
        XCTAssertNil(session.latestFrame(), "no pick, no frame")
        XCTAssertEqual(PickerCapture.mode(for: .window(owner: "x", windowID: 1)), .window)
        XCTAssertEqual(PickerCapture.mode(for: .region(.zero)), .display)
        XCTAssertEqual(PickerCapture.mode(for: .fullScreen(1)), .display)
    }

    func testPickSatisfiesOnlyTheMatchingTarget() throws {
        try XCTSkipUnless(PickerCapture.pickerAvailable, "macOS 13 has no system picker")
        let session = PickerCapture()
        session.install(picked: calculator)
        XCTAssertFalse(session.needsPicking(for: .window(owner: "Calculator", windowID: 4242)))
        XCTAssertFalse(session.needsPicking(for: .iphoneMirroring), "iPhone Mirroring is just a picked window")
        XCTAssertTrue(session.needsPicking(for: .window(owner: "Calculator", windowID: 9999)), "a different window id")
        XCTAssertTrue(session.needsPicking(for: .fullScreen(7)), "a window pick is not a display pick")

        session.install(picked: mainDisplay)
        XCTAssertFalse(session.needsPicking(for: .fullScreen(7)))
        XCTAssertTrue(session.needsPicking(for: .fullScreen(8)), "another display")
        XCTAssertFalse(session.needsPicking(for: .region(CGRect(x: 100, y: 100, width: 200, height: 100))))
        XCTAssertTrue(session.needsPicking(for: .region(CGRect(x: 3000, y: 100, width: 200, height: 100))),
                      "a region on another display needs that display")
        XCTAssertTrue(session.needsPicking(for: .window(owner: "Calculator", windowID: 4242)))
    }

    // MARK: - Stream errors

    func testTargetGoneErrorMarksNeedsPickingAndStopsTheRun() throws {
        try XCTSkipUnless(PickerCapture.pickerAvailable, "macOS 13 has no system picker")
        let session = PickerCapture()
        session.install(picked: calculator)
        var messages: [String] = []
        session.onFailure = { messages.append($0) }   // AppState's hook: it stops the run on this call
        let target = TargetSpec.window(owner: "Calculator", windowID: 4242)
        XCTAssertFalse(session.needsPicking(for: target))

        session.handleStreamError(targetGone())

        XCTAssertEqual(messages.count, 1, "the failure must reach the run owner exactly once")
        XCTAssertTrue(messages[0].contains("Pick the window again"), messages[0])
        XCTAssertTrue(messages[0].contains("gone"), "the line must say why: \(messages[0])")
        XCTAssertNil(session.picked, "the dead selection is dropped")
        XCTAssertTrue(session.needsPicking(for: target), "the saved target now asks to be picked again")
        XCTAssertFalse(session.isStreaming)
        XCTAssertNil(session.latestFrame(), "no stale frame after a failure")
    }

    func testAnyOtherStreamErrorAlsoEndsTheSession() throws {
        try XCTSkipUnless(PickerCapture.pickerAvailable, "macOS 13 has no system picker")
        let session = PickerCapture()
        session.install(picked: mainDisplay)
        var messages: [String] = []
        session.onFailure = { messages.append($0) }
        session.handleStreamError(NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3801,
                                          userInfo: [NSLocalizedDescriptionKey: "User declined"]))
        XCTAssertEqual(messages.count, 1)
        XCTAssertTrue(messages[0].contains("Pick the display again"), messages[0])
        XCTAssertTrue(session.needsPicking(for: .fullScreen(7)))
    }

    func testFailureMessageNamesWindowOrDisplay() {
        XCTAssertTrue(PickerCapture.failureMessage(for: targetGone(), kind: .window).contains("Pick the window again"))
        XCTAssertTrue(PickerCapture.failureMessage(for: targetGone(), kind: .display).contains("Pick the display again"))
    }

    // MARK: - Pixel math

    func testPixelSizeIsContentTimesScale() {
        let size = PickerCapture.pixelSize(contentRect: CGRect(x: 5, y: 5, width: 300, height: 400), scale: 2)
        XCTAssertEqual(size.width, 600)
        XCTAssertEqual(size.height, 800)
        let odd = PickerCapture.pixelSize(contentRect: CGRect(x: 0, y: 0, width: 301.5, height: 99.5), scale: 2)
        XCTAssertEqual(odd.width, 603)
        XCTAssertEqual(odd.height, 199)
        XCTAssertEqual(PickerCapture.pixelSize(contentRect: .zero, scale: 2).width, 1, "never a zero-sized stream")
    }

    func testRegionCropIsInFramePixels() throws {
        // 1920x1080 point display at 2x -> 3840x2160 frame.
        let crop = try XCTUnwrap(PickerCapture.cropRect(
            region: CGRect(x: 100, y: 50, width: 200, height: 100),
            displayBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            scale: 2, frameWidth: 3840, frameHeight: 2160))
        XCTAssertEqual(crop, CGRect(x: 200, y: 100, width: 400, height: 200))
    }

    func testRegionCropOnASecondDisplayUsesLocalCoordinates() throws {
        let crop = try XCTUnwrap(PickerCapture.cropRect(
            region: CGRect(x: 2020, y: -10, width: 200, height: 100),
            displayBounds: CGRect(x: 1920, y: -20, width: 1440, height: 900),
            scale: 2, frameWidth: 2880, frameHeight: 1800))
        XCTAssertEqual(crop, CGRect(x: 200, y: 20, width: 400, height: 200))
    }

    func testRegionCropIsClampedAndEmptyWhenOutside() throws {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let clamped = try XCTUnwrap(PickerCapture.cropRect(
            region: CGRect(x: 900, y: 450, width: 300, height: 300), displayBounds: display,
            scale: 1, frameWidth: 1000, frameHeight: 500))
        XCTAssertEqual(clamped, CGRect(x: 900, y: 450, width: 100, height: 50))
        XCTAssertNil(PickerCapture.cropRect(
            region: CGRect(x: 5000, y: 5000, width: 10, height: 10), displayBounds: display,
            scale: 1, frameWidth: 1000, frameHeight: 500))
    }

    // MARK: - Resize

    func testResizeReconfiguresOnlyWhenThePixelSizeChanged() {
        let configured = (width: 600, height: 800)
        XCTAssertNil(PickerCapture.resizedPixelSize(configured: configured,
                                                    liveBounds: CGRect(x: 0, y: 0, width: 300, height: 400), scale: 2),
                     "a move keeps the size: nothing to do")
        let wider = PickerCapture.resizedPixelSize(configured: configured,
                                                   liveBounds: CGRect(x: 50, y: 50, width: 350, height: 400), scale: 2)
        XCTAssertEqual(wider?.width, 700)
        XCTAssertEqual(wider?.height, 800)
        let taller = PickerCapture.resizedPixelSize(configured: configured,
                                                    liveBounds: CGRect(x: 0, y: 0, width: 300, height: 450), scale: 2)
        XCTAssertEqual(taller?.height, 900)
        XCTAssertNil(PickerCapture.resizedPixelSize(configured: configured,
                                                    liveBounds: CGRect(x: 0, y: 0, width: 0, height: 0), scale: 2),
                     "a window with no size (minimized) is ignored")
    }
}
