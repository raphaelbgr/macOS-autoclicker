import CoreGraphics
import XCTest

/// Capture-pixel -> global-point mapping. Action x/y are stored in CAPTURE
/// PIXEL space (docs/permissions-and-signing.md, gotcha 5) while CGEvent
/// positions are global POINTS, so Retina scale must be divided out.
final class CoordinateMappingTests: XCTestCase {
    private func mainDisplayScale() -> CGFloat {
        let id = CGMainDisplayID()
        let mode = CGDisplayCopyDisplayMode(id)!
        return CGFloat(mode.pixelWidth) / CGFloat(mode.width)
    }

    private func window(origin: CGPoint) -> CapturedWindow {
        CapturedWindow(windowID: 1, ownerName: "X", windowName: "", frame: CGRect(origin: origin, size: CGSize(width: 400, height: 300)),
                       ownerPID: 1, isOnScreen: true)
    }

    func testWindowTargetOnMainDisplayUsesBackingScale() {
        let scale = mainDisplayScale()
        let p = AutomationEngine.absolutePoint(x: 200, y: 100, target: .window(owner: "X", windowID: 1),
                                               window: window(origin: CGPoint(x: 100, y: 50)))
        XCTAssertEqual(p.x, 100 + 200 / scale, accuracy: 0.01, "pixel x must be divided by the display scale (=\(scale))")
        XCTAssertEqual(p.y, 50 + 100 / scale, accuracy: 0.01)
    }

    func testPurePixelToPointOnRetinaWindow() {
        let p = AutomationEngine.absolutePoint(x: 600, y: 300, origin: CGPoint(x: 100, y: 200), scale: 2)
        XCTAssertEqual(p, CGPoint(x: 400, y: 350))
    }

    func testPurePixelToPointOn1xDisplayIsIdentityPlusOrigin() {
        let p = AutomationEngine.absolutePoint(x: 15, y: 25, origin: CGPoint(x: 10, y: 20), scale: 1)
        XCTAssertEqual(p, CGPoint(x: 25, y: 45))
    }

    func testPurePointOnDisplayLeftOfMainHasNegativeGlobalOrigin() {
        // Secondary 1x display placed left of the main one: global x is negative.
        let p = AutomationEngine.absolutePoint(x: 100, y: 50, origin: CGPoint(x: -1920, y: 0), scale: 1)
        XCTAssertEqual(p, CGPoint(x: -1820, y: 50))
    }

    func testZeroOrInvalidScaleFallsBackTo1() {
        XCTAssertEqual(AutomationEngine.absolutePoint(x: 10, y: 10, origin: .zero, scale: 0), CGPoint(x: 10, y: 10))
    }

    func testRegionTargetOriginIsRegionRectNotZero() {
        // Region/fullscreen use a zero-frame sentinel window; the click must still
        // land inside the region, not at the screen's top-left.
        let sentinel = CapturedWindow(windowID: 0, ownerName: "[Entire Screen]", windowName: "", frame: .zero, ownerPID: 0, isOnScreen: true)
        let rect = CGRect(x: 500, y: 300, width: 400, height: 200)
        let o = AutomationEngine.captureOrigin(target: .region(rect), window: sentinel)
        XCTAssertEqual(o, CGPoint(x: 500, y: 300))
        let p = AutomationEngine.absolutePoint(x: 2 * 50, y: 2 * 20, target: .region(rect), window: sentinel)
        let scale = mainDisplayScale()
        XCTAssertEqual(p.x, 500 + 100 / scale, accuracy: 0.01)
        XCTAssertEqual(p.y, 300 + 40 / scale, accuracy: 0.01)
    }

    func testFullScreenTargetOriginIsDisplayOrigin() {
        let sentinel = CapturedWindow(windowID: 0, ownerName: "[Entire Screen]", windowName: "", frame: .zero, ownerPID: 0, isOnScreen: true)
        let did = CGMainDisplayID()
        let b = CGDisplayBounds(did)
        XCTAssertEqual(AutomationEngine.captureOrigin(target: .fullScreen(did), window: sentinel), b.origin)
        let p = AutomationEngine.absolutePoint(x: Int(b.width) * 2 - 2, y: 0, target: .fullScreen(did), window: sentinel)
        // The last pixel column of a full-screen capture lands inside the display.
        XCTAssertLessThan(p.x, b.maxX)
        XCTAssertGreaterThanOrEqual(p.x, b.maxX - 2)
    }

    func testDisplayScaleMatchesNativePixelsOverPoints() {
        let id = CGMainDisplayID()
        let mode = CGDisplayCopyDisplayMode(id)!
        XCTAssertEqual(AutomationEngine.displayScale(id), CGFloat(mode.pixelWidth) / CGFloat(mode.width))
        XCTAssertEqual(AutomationEngine.backingScale(containing: CGDisplayBounds(id)), AutomationEngine.displayScale(id))
        // A rect nowhere near any display falls back to the main display's scale.
        XCTAssertEqual(AutomationEngine.backingScale(containing: CGRect(x: -90000, y: -90000, width: 10, height: 10)),
                       AutomationEngine.displayScale(id))
    }
}
