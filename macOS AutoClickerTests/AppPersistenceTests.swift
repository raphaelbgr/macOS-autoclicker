import XCTest

final class AppPersistenceTests: XCTestCase {
    private var fixture: URL!
    private var suites: [String] = []

    override func setUpWithError() throws {
        fixture = FileManager.default.temporaryDirectory
            .appendingPathComponent("AutoClickerPersistenceTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for suite in suites {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        suites.removeAll()
        try FileManager.default.removeItem(at: fixture)
    }

    func testNormalLaunchKeepsProductionPathsAndIgnoresTestEnvironment() throws {
        let storage = makeStorage(arguments: [])
        XCTAssertFalse(storage.isUITest)
        XCTAssertNil(storage.defaultsSuiteName)
        XCTAssertTrue(storage.defaults === UserDefaults.standard)
        XCTAssertEqual(storage.root, fixture.appendingPathComponent("support/macOS-autoclicker", isDirectory: true))
        let project = try writeSentinel(in: storage.projectsDirectory)
        let log = try writeSentinel(in: storage.logsDirectory)

        try storage.handleLaunchArguments()

        XCTAssertEqual(try Data(contentsOf: project), Data("keep".utf8))
        XCTAssertEqual(try Data(contentsOf: log), Data("keep".utf8))
    }

    func testResetDeletesOnlyItsOwnFilesAndPreservesWindowPreferences() throws {
        let production = makeStorage(arguments: [])
        let productionProject = try writeSentinel(in: production.projectsDirectory)
        let productionLog = try writeSentinel(in: production.logsDirectory)
        let otherTest = makeStorage()
        let otherProject = try writeSentinel(in: otherTest.projectsDirectory)
        let storage = makeStorage()
        let project = try writeSentinel(in: storage.projectsDirectory)
        let log = try writeSentinel(in: storage.logsDirectory)
        storage.defaults.set(true, forKey: AppPersistence.onboardingKey)
        storage.defaults.set("frame", forKey: "NSWindow Frame MainWindow")
        let productionOnboarding = UserDefaults.standard.object(forKey: AppPersistence.onboardingKey) as? Bool

        try storage.handleLaunchArguments()

        XCTAssertFalse(FileManager.default.fileExists(atPath: project.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
        for sentinel in [productionProject, productionLog, otherProject] {
            XCTAssertEqual(try Data(contentsOf: sentinel), Data("keep".utf8))
        }
        XCTAssertFalse(storage.defaults.bool(forKey: AppPersistence.onboardingKey))
        XCTAssertEqual(storage.defaults.string(forKey: "NSWindow Frame MainWindow"), "frame")
        XCTAssertEqual(UserDefaults.standard.object(forKey: AppPersistence.onboardingKey) as? Bool, productionOnboarding)
        // Reset must also succeed before the store has been created.
        try storage.handleLaunchArguments()
    }

    func testOnboardingResetTakesPrecedenceOverSkip() throws {
        let storage = makeStorage(arguments: ["-uitest-onboarding-test", "-uitest-skip-onboarding"])
        let project = try writeSentinel(in: storage.projectsDirectory)
        storage.defaults.set(true, forKey: AppPersistence.onboardingKey)

        try storage.handleLaunchArguments()

        XCTAssertFalse(storage.defaults.bool(forKey: AppPersistence.onboardingKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.path))
    }

    func testSkipAppliesAfterResetAndDoesNotResetFilesByItself() throws {
        let id = UUID().uuidString
        let storage = makeStorage(arguments: ["-uitest-reset", "-uitest-skip-onboarding"], id: id)
        try storage.handleLaunchArguments()
        XCTAssertTrue(storage.defaults.bool(forKey: AppPersistence.onboardingKey))
        let project = try writeSentinel(in: storage.projectsDirectory)

        let relaunch = makeStorage(arguments: ["-uitest-skip-onboarding"], id: id)
        try relaunch.handleLaunchArguments()

        XCTAssertEqual(try Data(contentsOf: project), Data("keep".utf8))
        XCTAssertTrue(relaunch.defaults.bool(forKey: AppPersistence.onboardingKey))
        XCTAssertEqual(storage.root, relaunch.root)
        XCTAssertEqual(storage.defaultsSuiteName, relaunch.defaultsSuiteName)
    }

    func testDifferentTestIDsSeparateFilesAndPreferences() throws {
        let first = makeStorage()
        let second = makeStorage()
        first.defaults.set("first", forKey: "testMarker")
        let project = try writeSentinel(in: first.projectsDirectory)

        XCTAssertNotEqual(first.root, second.root)
        XCTAssertNotEqual(first.defaultsSuiteName, second.defaultsSuiteName)
        XCTAssertNil(second.defaults.string(forKey: "testMarker"))
        try second.handleLaunchArguments()
        XCTAssertEqual(try Data(contentsOf: project), Data("keep".utf8))
        XCTAssertEqual(first.defaults.string(forKey: "testMarker"), "first")
    }

    func testRunnerAndAppShareStorageDespiteDifferentTemporaryDirectories() {
        let id = UUID().uuidString
        let runnerDirectory = fixture.appendingPathComponent("runner", isDirectory: true)
        let environment = [
            AppPersistence.testIDEnvironmentKey: id,
            AppPersistence.testTemporaryDirectoryEnvironmentKey: runnerDirectory.path
        ]
        let runner = AppPersistence(arguments: ["-uitest-reset"], environment: environment,
                                    temporaryDirectory: runnerDirectory)
        let app = AppPersistence(arguments: ["-uitest-reset"], environment: environment,
                                 temporaryDirectory: fixture.appendingPathComponent("app"))
        suites.append(runner.defaultsSuiteName!)
        XCTAssertEqual(runner.root, app.root)
        XCTAssertEqual(app.root, runnerDirectory.appendingPathComponent("macOS-autoclicker-uitests/\(id)", isDirectory: true))
        let normal = AppPersistence(arguments: [], environment: environment,
                                    applicationSupport: fixture.appendingPathComponent("support"))
        XCTAssertFalse(normal.isUITest)
        XCTAssertNotEqual(normal.root, app.root)
    }

    func testMissingOrMalformedIDStillUsesFreshTemporaryStorage() {
        for arguments in [["-uitest-reset"], ["-uitest-onboarding-test"], ["-uitest-skip-onboarding"]] {
            for id in [nil, "", "../../support/macOS-autoclicker"] as [String?] {
                let first = makeStorage(arguments: arguments, id: id)
                let second = makeStorage(arguments: arguments, id: id)
                XCTAssertTrue(first.isUITest)
                XCTAssertEqual(first.root.deletingLastPathComponent(),
                               fixture.appendingPathComponent("temp/macOS-autoclicker-uitests", isDirectory: true))
                XCTAssertNotNil(UUID(uuidString: first.root.lastPathComponent))
                XCTAssertNotEqual(first.root, second.root)
            }
        }
    }

    private func makeStorage(arguments: [String] = ["-uitest-reset"], id: String? = UUID().uuidString) -> AppPersistence {
        let storage = AppPersistence(
            arguments: arguments,
            environment: id.map { [AppPersistence.testIDEnvironmentKey: $0] } ?? [:],
            applicationSupport: fixture.appendingPathComponent("support", isDirectory: true),
            temporaryDirectory: fixture.appendingPathComponent("temp", isDirectory: true)
        )
        if let suite = storage.defaultsSuiteName { suites.append(suite) }
        return storage
    }

    private func writeSentinel(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("sentinel")
        try Data("keep".utf8).write(to: file)
        return file
    }
}
