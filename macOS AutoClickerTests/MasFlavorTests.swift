import ApplicationServices
import CoreGraphics
import XCTest

/// Build-flavor behavior. The same tests run in the standard build and in the
/// Mac App Store build (`SWIFT_ACTIVE_COMPILATION_CONDITIONS` containing `MAS`);
/// each assertion states what that flavor must do.
final class MasFlavorTests: XCTestCase {

    func testAvailableActionTypesMatchFlavor() {
        XCTAssertTrue(ActionType.click.isAvailableInThisBuild)
        XCTAssertTrue(ActionType.availableCases.contains(.click))
        #if MAS
        XCTAssertEqual(ActionType.availableCases, [.click])
        XCTAssertFalse(ActionType.openApp.isAvailableInThisBuild)
        XCTAssertFalse(ActionType.closeApp.isAvailableInThisBuild)
        #else
        XCTAssertEqual(Set(ActionType.availableCases), Set(ActionType.allCases))
        XCTAssertTrue(ActionType.openApp.isAvailableInThisBuild)
        XCTAssertTrue(ActionType.closeApp.isAvailableInThisBuild)
        #endif
    }

    /// Projects saved by the standard build can hold open/close actions. The
    /// MAS build must still load and re-save them untouched (the engine skips them).
    func testPhoneOnlyActionsStillDecodeAndRoundTripInEveryFlavor() throws {
        let json = #"{"delay_ms":0,"x":5,"y":6,"click_type":"single","label":"launch","action_type":"open_app","open_method":"spotlight","app_name":"Notes"}"#
        let action = try JSONDecoder().decode(ClickAction.self, from: Data(json.utf8))
        XCTAssertEqual(action.actionType, .openApp)
        XCTAssertEqual(action.appName, "Notes")
        let again = try JSONDecoder().decode(ClickAction.self, from: JSONEncoder().encode(action))
        XCTAssertEqual(again.actionType, .openApp)
        XCTAssertEqual(again.appName, "Notes")
    }

    /// A project saved with the iPhone Mirroring target must load in every edition.
    /// The store edition has no such preset, so it falls back to an unchosen Window target.
    func testSavedIPhoneMirroringTargetLoadsAndFallsBackInStoreEdition() throws {
        var saved = ProjectSettings()
        saved.target = .iphoneMirroring
        let loaded = try JSONDecoder().decode(ProjectSettings.self, from: JSONEncoder().encode(saved))
        XCTAssertTrue(loaded.target.enablesIOSActions, "the file itself still decodes as iPhone Mirroring")
        let usable = loaded.target.normalizedForThisBuild
        #if MAS
        XCTAssertFalse(usable.enablesIOSActions)
        XCTAssertTrue(usable.isUnconfigured, "falls back to Window with nothing chosen")
        #else
        XCTAssertTrue(usable.enablesIOSActions)
        #endif
        // Other targets are never changed.
        let region = TargetSpec.region(CGRect(x: 1, y: 2, width: 3, height: 4))
        XCTAssertEqual(region.normalizedForThisBuild.displayName, region.displayName)
    }

    func testIPhoneMirroringScriptingMatchesFlavor() {
        #if MAS
        XCTAssertFalse(IPhoneMirroringController.isScriptingAvailable)
        // No AppleScript path exists: these must fail without trying anything.
        XCTAssertFalse(IPhoneMirroringController.sendCommand(.home))
        XCTAssertFalse(IPhoneMirroringController.sendCommand(.appSwitcher))
        XCTAssertFalse(IPhoneMirroringController.sendCommand(.spotlight))
        XCTAssertFalse(IPhoneMirroringController.typeText("Notes"))
        #else
        XCTAssertTrue(IPhoneMirroringController.isScriptingAvailable)
        #endif
        XCTAssertEqual(IPhoneMirroringController.bundleIdentifier, "com.apple.ScreenContinuity")
    }

    func testInputPermissionCheckMatchesFlavor() {
        #if MAS
        // Sandboxed build: the permission is the event-posting privilege, not AXIsProcessTrusted.
        XCTAssertEqual(ClickExecutor.hasAccessibilityPermission, CGPreflightPostEventAccess())
        #else
        XCTAssertEqual(ClickExecutor.hasAccessibilityPermission, AXIsProcessTrusted())
        #endif
    }
}

/// Capture only goes through the system picker: with nothing picked in this
/// launch, no capture entry point produces a picture or a window.
final class ScreenCaptureWithoutPickTests: XCTestCase {

    private let sampleWindow = CapturedWindow(windowID: 1, ownerName: "X", windowName: "w",
                                              frame: CGRect(x: 0, y: 0, width: 100, height: 100),
                                              ownerPID: 1, isOnScreen: true)

    func testNothingIsCapturedOrResolvedWithoutAPick() throws {
        try XCTSkipUnless(PickerCapture.pickerAvailable, "macOS 13 uses the legacy path")
        PickerCapture.shared.drop()
        XCTAssertNil(ScreenCapture.resolveWindow(for: .window(owner: "X", windowID: 1)))
        XCTAssertNil(ScreenCapture.resolveWindow(for: .iphoneMirroring))
        XCTAssertNil(ScreenCapture.capture(for: .window(owner: "X", windowID: 1), resolvedWindow: sampleWindow))
        XCTAssertNil(ScreenCapture.capture(for: .region(CGRect(x: 0, y: 0, width: 50, height: 50)), resolvedWindow: nil))
        XCTAssertNil(ScreenCapture.capture(for: .fullScreen(CGMainDisplayID()), resolvedWindow: nil))
    }
}
