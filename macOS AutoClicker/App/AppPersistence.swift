import Foundation

/// Select storage before any launch hooks, project loading, or logging run.
/// Every UI-test launch uses its own temporary directory and defaults suite.
struct AppPersistence: Sendable {
    static let current = AppPersistence()
    static let testIDEnvironmentKey = "MACOS_AUTOCLICKER_UITEST_ID"
    static let testTemporaryDirectoryEnvironmentKey = "MACOS_AUTOCLICKER_UITEST_TEMP_DIRECTORY"
    static let onboardingKey = "hasCompletedPermissionOnboarding"

    let root: URL
    let defaultsSuiteName: String?
    private let arguments: [String]

    var isUITest: Bool { defaultsSuiteName != nil }
    var projectsDirectory: URL { root.appendingPathComponent("projects", isDirectory: true) }
    var logsDirectory: URL { root.appendingPathComponent("logs", isDirectory: true) }
    var defaults: UserDefaults {
        if let defaultsSuiteName {
            // Never fall back to the production defaults for a test launch.
            guard let defaults = UserDefaults(suiteName: defaultsSuiteName) else {
                fatalError("Could not create isolated UI-test preferences")
            }
            return defaults
        }
        return .standard
    }

    init(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        applicationSupport: URL = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) {
        self.arguments = arguments
        if arguments.contains(where: { $0.hasPrefix("-uitest") }) {
            // Accept a UUID as the path component. Missing or malformed IDs
            // still get isolated storage instead of falling back to user data.
            let id = environment[Self.testIDEnvironmentKey]
                .flatMap(UUID.init(uuidString:)) ?? UUID()
            // The UI runner and the app can have different macOS temporary
            // directories. Use the runner's directory when it supplies one.
            let testTemporaryDirectory = environment[Self.testTemporaryDirectoryEnvironmentKey]
                .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
                ?? temporaryDirectory
            root = testTemporaryDirectory
                .appendingPathComponent("macOS-autoclicker-uitests", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
            defaultsSuiteName = "com.fastsoftware.mac-autoclicker.uitests.\(id.uuidString)"
        } else {
            root = applicationSupport.appendingPathComponent("macOS-autoclicker", isDirectory: true)
            defaultsSuiteName = nil
        }
    }

    func handleLaunchArguments() throws {
        guard isUITest else { return }
        let isOnboardingTest = arguments.contains("-uitest-onboarding-test")
        if arguments.contains("-uitest-reset") || isOnboardingTest {
            // Preserve window-restoration preferences. Only test-owned files
            // and the app's onboarding flag need to be reset.
            if FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.removeItem(at: root)
            }
            defaults.set(false, forKey: Self.onboardingKey)
        }
        if arguments.contains("-uitest-skip-onboarding") && !isOnboardingTest {
            defaults.set(true, forKey: Self.onboardingKey)
        }
    }
}
