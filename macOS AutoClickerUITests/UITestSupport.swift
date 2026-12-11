import XCTest

extension XCTestCase {
    /// Give each test a stable store across app relaunches, then clean it up.
    func isolateStorage(for app: XCUIApplication) {
        let id = UUID().uuidString
        app.launchEnvironment[AppPersistence.testIDEnvironmentKey] = id
        app.launchEnvironment[AppPersistence.testTemporaryDirectoryEnvironmentKey] = FileManager.default.temporaryDirectory.path
        let persistence = AppPersistence(
            arguments: ["-uitest"],
            environment: app.launchEnvironment
        )
        addTeardownBlock {
            app.terminate()
            if FileManager.default.fileExists(atPath: persistence.root.path) {
                try FileManager.default.removeItem(at: persistence.root)
            }
            if let suite = persistence.defaultsSuiteName {
                persistence.defaults.removePersistentDomain(forName: suite)
            }
        }
    }
}
