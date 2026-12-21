//
//  MacOSAutoClickerApp.swift
//  macOS AutoClicker
//
//  Application entry point. SwiftUI lifecycle, single main window.
//

import SwiftUI
import KeyboardShortcuts

@main
struct MacOSAutoClickerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup(DesignTokens.Brand.name) {
            ContentView()
                .environmentObject(appState)
                .frame(minWidth: 1100, minHeight: 650)
                .onAppear(perform: setupGlobalHotkey)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Project") { appState.newProject() }
                    .keyboardShortcut("n", modifiers: .command)
                Button("Import Project…") { appState.importProject() }
                Button("Export Project…") { appState.exportProject() }
                    .disabled(appState.selectedProjectName == nil)
            }

            CommandGroup(replacing: .appInfo) {
                Button("About \(DesignTokens.Brand.name)") { Self.showAboutPanel() }
            }

            CommandGroup(replacing: .help) {
                HelpMenuItem()
                #if !MAS
                Button("Permissions and Signing Guide") { Self.open(Self.docsURL("docs/permissions-and-signing.md")) }
                Button("iPhone Mirroring Guide") { Self.open(Self.docsURL("docs/iphone-mirroring-guide.md")) }
                #endif
                Divider()
                Button("Contact Support…") { SupportContact.compose() }
                    .help("Write an email to \(SupportContact.address). It starts with your app version and macOS version.")
                Button("Privacy Policy") { Self.open(Self.privacyURL) }
            }

            CommandMenu("Automation") {
                Button("Start") { appState.startAutomation() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(appState.automationRunning)
                Button("Stop") { appState.stopAutomation() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!appState.automationRunning)
                Divider()
                Button("Add Action") { appState.presentAddAction() }
                    .keyboardShortcut(.return, modifiers: [.command])
            }
            // Settings… (⌘,) comes from the Settings scene below. A custom
            // replacement that sent the private showSettingsWindow: selector
            // silently did nothing on current macOS.
        }
        .defaultSize(width: 1280, height: 800)

        Window(HelpWindow.title, id: HelpWindow.id) {
            HelpView()
        }
        .defaultSize(width: 980, height: 720)

        Settings {
            SettingsView(appState: appState)
        }
    }

    private static let repoURL = "https://github.com/raphaelbgr/macOS-autoclicker"
    private static func docsURL(_ path: String) -> URL {
        URL(string: path == "README.md" ? repoURL + "#readme" : "\(repoURL)/blob/main/\(path)")!
    }
    private static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    /// The privacy statement. The store edition points at the page registered in App Store Connect.
    private static var privacyURL: URL {
        #if MAS
        return URL(string: "https://raphaelbgr.github.io/macOS-autoclicker/privacy.html")!
        #else
        return docsURL("README.md#privacy")
        #endif
    }

    /// Standard About panel (replaces the old Settings → About tab, D20) with the
    /// privacy statement App Store Review Guideline 5.1.1 expects inside the app.
    private static func showAboutPanel() {
        let credits = NSMutableAttributedString(
            string: "Native window, region and screen automation. All matching, OCR and click logic runs locally; the app makes no network connections.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        #if MAS
        credits.append(NSAttributedString(string: "Privacy policy", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: privacyURL]))
        #else
        credits.append(NSAttributedString(string: "Privacy and source", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: URL(string: repoURL + "#privacy")!]))
        #endif
        credits.append(NSAttributedString(string: "\nSupport: ", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]))
        credits.append(NSAttributedString(string: SupportContact.address, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: URL(string: "mailto:\(SupportContact.address)")!]))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Registered once per process: `onAppear` fires again when the window is
    /// closed and reopened, and a second handler would make the toggle fire
    /// twice (start, then immediately stop).
    private static var hotkeyRegistered = false

    private func setupGlobalHotkey() {
        guard !Self.hotkeyRegistered else { return }
        Self.hotkeyRegistered = true
        KeyboardShortcuts.onKeyUp(for: .toggleAutomation) {
            if appState.automationRunning {
                appState.stopAutomation()
            } else {
                appState.startAutomation()
            }
        }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard AppPersistence.current.isUITest else { return }
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            guard let window = NSApp.windows.first(where: { $0.canBecomeMain }) else { return }
            // UI tests always start from the default size: the frame autosave is
            // shared with earlier runs, and a window left at the minimum size by a
            // previous test hides form rows below the fold.
            window.setContentSize(NSSize(width: 1280, height: 800))
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }
}
