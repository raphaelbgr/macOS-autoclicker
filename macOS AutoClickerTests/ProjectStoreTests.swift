import AppKit
import XCTest

final class ProjectStoreTests: ProjectIsolatedTestCase {
    private func makeImageFile(_ name: String, in dir: URL, seed: Int) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try TestImages.writePNG(TestImages.pattern(64, 64, seed: seed), to: url)
        return url
    }

    func testSaveAndLoadTimelineAndSettings() throws {
        let p = Project(name: "roundtrip")
        var tl = Timeline(name: "roundtrip", actions: [ClickAction(x: 3, y: 4, label: "a", matchTexts: "Go")])
        tl.loop = true
        try p.saveTimeline(tl)
        try p.saveSettings(ProjectSettings(threshold: 0.5, target: .fullScreen(9)))
        XCTAssertTrue(p.timelinePath.path.hasPrefix(sandbox.path), "project must live in the sandbox")
        XCTAssertEqual(p.loadTimeline()?.actions.first?.matchTexts, "Go")
        XCTAssertEqual(p.loadTimeline()?.loop, true)
        XCTAssertEqual(p.loadSettings().target, .fullScreen(9))
        XCTAssertEqual(Project.listProjects(), ["roundtrip"])
    }

    func testLoadOfMissingOrCorruptFilesIsSafe() throws {
        let p = Project(name: "broken")
        XCTAssertNil(p.loadTimeline())
        XCTAssertEqual(p.loadSettings(), ProjectSettings())
        try p.ensureExists()
        try Data("not json".utf8).write(to: p.timelinePath)
        try Data("{".utf8).write(to: p.settingsPath)
        XCTAssertNil(p.loadTimeline())
        XCTAssertEqual(p.loadSettings(), ProjectSettings())
    }

    func testSaveActionScreenshotWritesPNGAndLoadsBack() throws {
        let p = Project(name: "shots")
        let img = NSImage(cgImage: TestImages.pattern(40, 30, seed: 1), size: NSSize(width: 40, height: 30))
        let name = try p.saveActionScreenshot(index: 2, image: img)
        XCTAssertTrue(name.hasPrefix("action_2_") && name.hasSuffix(".png"))
        XCTAssertFalse(name.contains("/"), "stored path must be relative")
        XCTAssertNotNil(p.loadActionScreenshot(pathOrName: name))
        XCTAssertNil(p.loadActionScreenshot(pathOrName: ""))
        XCTAssertNil(p.loadActionScreenshot(pathOrName: "missing.png"))
    }

    func testFolderImportCopiesAbsolutePathScreenshotsAndRewritesToBasename() throws {
        // Source folder is a legacy project whose timeline points at ABSOLUTE
        // paths in a separate directory (neither in screenshots/).
        let src = sandbox.appendingPathComponent("legacy", isDirectory: true)
        let elsewhere = sandbox.appendingPathComponent("elsewhere", isDirectory: true)
        let abs = try makeImageFile("ref_abs.png", in: elsewhere, seed: 3)
        _ = try makeImageFile("ref_in_folder.png", in: src.appendingPathComponent("screenshots"), seed: 4)
        let tl = Timeline(name: "legacy", actions: [
            ClickAction(label: "abs", screenshotPath: abs.path),
            ClickAction(label: "rel", screenshotPath: "ref_in_folder.png"),
        ])
        try JSONEncoder().encode(tl).write(to: src.appendingPathComponent("timeline.json"))
        try Data(#"{"target_app":"12::iPhone Mirroring::x"}"#.utf8).write(to: src.appendingPathComponent("settings.json"))

        let p = try Project.importFrom(folder: src, as: "imported")
        try FileManager.default.removeItem(at: elsewhere)   // import must be self-contained
        let loaded = try XCTUnwrap(p.loadTimeline())
        XCTAssertEqual(loaded.actions.map(\.screenshotPath), ["ref_abs.png", "ref_in_folder.png"])
        for a in loaded.actions {
            XCTAssertNotNil(p.loadActionScreenshot(pathOrName: a.screenshotPath), "\(a.label) screenshot must resolve")
        }
        XCTAssertEqual(p.loadSettings().target, .iphoneMirroring)
    }

    func testFolderImportWithoutTimelineThrows() throws {
        let src = sandbox.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        XCTAssertThrowsError(try Project.importFrom(folder: src)) { e in
            XCTAssertEqual(e as? ProjectError, .missingTimeline)
        }
        XCTAssertEqual(Project.listProjects(), [], "a failed import must not leave an empty project behind")
    }

    func testBareTimelineImportLegacyFormat() throws {
        // The legacy bare format: top-level name/loop/actions with timestamp_ms
        // and absolute screenshot_path.
        let shotDir = sandbox.appendingPathComponent("py-shots", isDirectory: true)
        let shot = try makeImageFile("btn.png", in: shotDir, seed: 5)
        let raw: [String: Any] = [
            "name": "Sky force",
            "loop": true,
            "loop_count": 2,
            "actions": [
                ["timestamp_ms": 750, "x": 100, "y": 200, "click_type": "double", "screenshot_path": shot.path, "threshold": 0.9],
                ["x": 1, "y": 2, "screenshot_path": "/nonexistent/gone.png"],
            ],
        ]
        let file = sandbox.appendingPathComponent("Sky force reloaded clicks.json")
        try JSONSerialization.data(withJSONObject: raw).write(to: file)

        let p = try Project.importFrom(timelineFile: file)
        XCTAssertEqual(p.name, "Sky force")
        let tl = try XCTUnwrap(p.loadTimeline())
        XCTAssertEqual(tl.actions[0].delayMs, 750)
        XCTAssertEqual(tl.actions[0].clickType, .double)
        XCTAssertEqual(tl.actions[0].threshold, 0.9)
        XCTAssertEqual(tl.actions[0].screenshotPath, "btn.png")
        XCTAssertEqual(tl.actions[1].screenshotPath, "gone.png")
        XCTAssertTrue(tl.loop); XCTAssertEqual(tl.loopCount, 2)
        XCTAssertNotNil(p.loadActionScreenshot(pathOrName: "btn.png"))
        XCTAssertNil(p.loadActionScreenshot(pathOrName: "gone.png"))
        XCTAssertTrue(p.hasSettings)
    }

    func testBareTimelineImportResolvesRelativePathNextToFile() throws {
        let dir = sandbox.appendingPathComponent("flat", isDirectory: true)
        _ = try makeImageFile("near.png", in: dir, seed: 6)
        let file = dir.appendingPathComponent("clicks.json")
        try JSONSerialization.data(withJSONObject: ["actions": [["screenshot_path": "near.png"]]]).write(to: file)
        let p = try Project.importFrom(timelineFile: file)
        XCTAssertEqual(p.name, "Untitled")   // timeline.name default wins over the file stem
        XCTAssertNotNil(p.loadActionScreenshot(pathOrName: "near.png"))
    }

    func testExportThenReimportIsSelfContained() throws {
        let p = Project(name: "exp")
        let img = NSImage(cgImage: TestImages.pattern(32, 32, seed: 8), size: NSSize(width: 32, height: 32))
        let shot = try p.saveActionScreenshot(index: 0, image: img)
        try p.saveTimeline(Timeline(name: "exp", actions: [ClickAction(x: 7, y: 8, screenshotPath: shot)]))
        try p.saveSettings(ProjectSettings(threshold: 0.4))
        let out = sandbox.appendingPathComponent("exported", isDirectory: true)
        try p.exportTo(folder: out)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.appendingPathComponent("screenshots/\(shot)").path))

        let q = try Project.importFrom(folder: out, as: "exp-copy")
        XCTAssertEqual(q.loadTimeline()?.actions.first?.x, 7)
        XCTAssertEqual(q.loadSettings().threshold, 0.4)
        XCTAssertNotNil(q.loadActionScreenshot(pathOrName: shot))
    }
}
