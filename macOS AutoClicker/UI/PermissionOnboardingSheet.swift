//
//  PermissionOnboardingSheet.swift
//  macOS AutoClicker
//
//  First-launch TCC prompt flow. Explains why we need each permission and
//  triggers the actual macOS prompt, then deep-links to System Settings
//  for the toggle step (TCC itself requires a manual user toggle).
//
//  Layout contract (D02/U14): the card never grows taller than its container.
//  Everything above the button row scrolls; Skip / Continue stay pinned.
//

import SwiftUI
import ApplicationServices

/// Session-scoped state shared with the main window's permission gate.
enum PermissionGate {
    /// Set when the user presses "Skip for now". The main window's 2 s
    /// permission gate must not re-show the card while this is true (U11);
    /// it should offer a non-blocking "Permissions missing — Fix" affordance
    /// instead and re-gate only on Start / Capture.
    @MainActor static var sessionSkipped = false
}

struct PermissionOnboardingSheet: View {
    @ObservedObject var appState: AppState
    @AppStorage(AppPersistence.onboardingKey, store: AppPersistence.current.defaults)
    private var hasCompleted = false
    /// Bound to MainWindow's overlay presentation, so setting this false
    /// actually hides the onboarding card.
    @Binding var isPresented: Bool
    @State private var screenRecordingRequested = false
    @State private var accessibilityRequested = false
    @State private var automationRequested = false
    /// Cached permission status. Probed asynchronously on appear so the TCC
    /// calls (CGWindowListCopyWindowInfo / CGPreflightPostEventAccess) never
    /// run inside SwiftUI's synchronous body evaluation — those calls can
    /// block or trigger system prompts that stall the render under XCUITest.
    @State private var screenRecordingGranted = false
    @State private var accessibilityGranted = false
    @State private var automationGranted = false
    /// Measured height of the scrolling content, so the card hugs its content
    /// when it fits and scrolls when it does not.
    @State private var contentHeight: CGFloat = 480
    @State private var troubleshootingExpanded = false

    private var brand: String { DesignTokens.Brand.name }

    /// Automation (Apple Events to System Events) matters only for the
    /// iPhone Mirroring preset (U20).
    private var needsAutomation: Bool {
        if case .iphoneMirroring = appState.settings.target { return true }
        return false
    }

    var body: some View {
        GeometryReader { geo in
            card
                .frame(maxHeight: max(260, geo.size.height - 2 * DesignTokens.Spacing.xl))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { probePermissions() }
        // Re-check when the user returns from System Settings, so a grant
        // registers immediately instead of showing a stale status.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            probePermissions()
        }
        // Poll the live permission state every 2s while onboarding is visible —
        // Accessibility (AXIsProcessTrusted) updates live, so the row flips to
        // Granted within ~2s of the toggle. probePermissions() re-queries the
        // system on every call (no cached value).
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            probePermissions()
        }
    }

    // MARK: - Card

    private var card: some View {
        VStack(spacing: DesignTokens.Spacing.m) {
            ScrollView {
                scrollingContent
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                        }
                    )
            }
            .scrollIndicators(.automatic)
            .frame(maxHeight: contentHeight)
            .onPreferenceChange(ContentHeightKey.self) { if $0 > 0 { contentHeight = $0 } }

            buttonRow
        }
        .padding(DesignTokens.Spacing.s)
        .glassCard(cornerRadius: DesignTokens.Radius.large)
    }

    private var scrollingContent: some View {
        VStack(spacing: DesignTokens.Spacing.l) {
            header

            permissionRow(
                icon: "rectangle.dashed.badge.record",
                title: "Screen Recording",
                description: "Capture the window or region you want to automate.",
                granted: screenRecordingGranted,
                actionTitle: "Open Settings",
                action: requestScreenRecording,
                needsRestart: screenRecordingRequested
            )

            permissionRow(
                icon: "hand.tap.fill",
                title: "Accessibility",
                description: "Send synthetic clicks to the target window.",
                granted: accessibilityGranted,
                actionTitle: "Request Access",
                action: requestAccessibility,
                needsRestart: false
            )

            if needsAutomation {
                permissionRow(
                    icon: "applescript",
                    title: "Automation",
                    description: "Let \(brand) send Home, App Switcher and Spotlight commands to iPhone Mirroring through System Events.",
                    granted: automationGranted,
                    actionTitle: "Request Access",
                    action: requestAutomation,
                    needsRestart: false
                )
            }

            executablePathSection

            troubleshooting
        }
        .padding(.horizontal, DesignTokens.Spacing.s)
        .padding(.vertical, DesignTokens.Spacing.xs)
    }

    private var header: some View {
        VStack(spacing: DesignTokens.Spacing.s) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: DesignTokens.Size.emptyIcon))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(needsAutomation ? "Three permissions to enable" : "Two permissions to enable")
                .font(DesignTokens.TypeRamp.pageTitle)
                .help("Every permission listed here is required; none is optional")
            Text("\(brand) needs these to capture windows and send clicks. Everything runs on your Mac — no data ever leaves your system.")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .help("All screenshot, OCR, and click processing happens locally on this Mac — nothing is uploaded")
            Label("Emergency stop from any app: \(HotkeyDisplay.current) (⌘. inside the app)", systemImage: "stop.circle")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .help("Global stop/start shortcut. Change it in Settings → Hotkey")
        }
    }

    private var buttonRow: some View {
        HStack(spacing: DesignTokens.Spacing.m) {
            Spacer()
            Button("Skip for now") {
                PermissionGate.sessionSkipped = true
                hasCompleted = true
                isPresented = false
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("onboardingSkipButton")
            .help("Close this screen for now. Capture and clicking will not work until both permissions are granted")
            Button("Continue") {
                hasCompleted = true
                isPresented = false
            }
            .buttonStyle(.borderedProminent)
            .disabled(!allGranted)
            .accessibilityIdentifier("onboardingDoneButton")
            .help(allGranted ? "Both permissions are granted. Close this setup screen"
                             : "Available once every permission above is granted")
        }
        .padding(.horizontal, DesignTokens.Spacing.s)
        .padding(.bottom, DesignTokens.Spacing.xs)
    }

    private var allGranted: Bool {
        screenRecordingGranted && accessibilityGranted && (!needsAutomation || automationGranted)
    }

    /// Probe TCC permissions on a background thread so the main thread (which
    /// drives both SwiftUI rendering and XCUITest's accessibility queries) is
    /// never blocked by CGWindowListCopyWindowInfo or CGPreflightPostEventAccess.
    private func probePermissions() {
        let checkAutomation = needsAutomation
        DispatchQueue.global(qos: .userInitiated).async {
            let sr = ScreenCapture.hasScreenRecordingPermission
            let ax = ClickExecutor.hasAccessibilityPermission
            let au = checkAutomation ? Self.automationStatus(prompt: false) == noErr : false
            DispatchQueue.main.async {
                screenRecordingGranted = sr
                accessibilityGranted = ax
                automationGranted = au
            }
        }
    }

    /// Apple Events permission for System Events (the app iPhone Mirroring
    /// commands are sent through). `prompt: false` never shows a dialog.
    private nonisolated static func automationStatus(prompt: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.systemevents")
        guard let desc = target.aeDesc else { return OSStatus(procNotFound) }
        return AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, prompt)
    }

    /// Quit and relaunch. Screen Recording (and a stale grant after an app
    /// update) only take effect on a fresh launch, so this opens a new instance
    /// and terminates the current one.
    private func relaunchApp() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func requestScreenRecording() {
        // TCC requires the user to manually toggle in System Settings.
        // Triggering a capture attempt prompts the system to show the dialog
        // for the first time, then we deep-link.
        _ = ScreenCapture.listWindows()
        screenRecordingRequested = true
        openSystemSettings("Privacy & Security", paneID: "com.apple.preference.security?Privacy_ScreenCapture")
    }

    private func requestAccessibility() {
        _ = ClickExecutor.requestPostEventPermission()
        accessibilityRequested = true
        openSystemSettings("Privacy & Security", paneID: "com.apple.preference.security?Privacy_Accessibility")
    }

    private func requestAutomation() {
        automationRequested = true
        DispatchQueue.global(qos: .userInitiated).async {
            _ = Self.automationStatus(prompt: true)
        }
        openSystemSettings("Privacy & Security", paneID: "com.apple.preference.security?Privacy_Automation")
    }

    private func openSystemSettings(_ displayName: String, paneID: String) {
        if let url = URL(string: "x-apple.systempreferences:\(paneID)") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Executable path display

    /// Path of the running .app bundle and its inner executable. Shown so the
    /// user can find the exact binary macOS needs added to the Accessibility
    /// and Screen Recording lists via the `+` flow in System Settings.
    private var bundlePath: String { Bundle.main.bundlePath }
    private var bundleFileName: String { Bundle.main.bundleURL.lastPathComponent }
    private var executablePath: String? { Bundle.main.executableURL?.path }

    @ViewBuilder
    private var executablePathSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s) {
            Label("Not in the list? Add the app manually", systemImage: "folder.badge.plus")
                .font(DesignTokens.TypeRamp.section)
                .help("If macOS doesn’t list this app in Privacy & Security, add it by its exact file path")

            Text("If “\(brand)” isn’t already shown in the Accessibility or Screen Recording list, add it using the exact path below:")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help("A fresh build may not appear in the system list until you add it via the + button and this path")

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                // The .app file name is the one thing the "+" step needs, so it
                // always shows on its own line; the long path may truncate in
                // the middle but never loses its ending.
                Text(bundleFileName)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("onboardingBundleName")
                Text(bundlePath)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboardingBundlePath")
                    .help(bundlePath)
                if let exec = executablePath, exec != bundlePath {
                    Text(exec)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("\(exec) — the inner executable binary. Rarely needed, but some setups ask for it instead of the .app")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DesignTokens.Spacing.s)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
                    .fill(.regularMaterial)
            )

            HStack(spacing: DesignTokens.Spacing.s) {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("onboardingRevealInFinderButton")
                .help("Open a Finder window with this app selected so you can drag it into the Privacy list")

                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(bundlePath, forType: .string)
                } label: {
                    Label("Copy Path", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("onboardingCopyPathButton")
                .help("Copy the .app path to the clipboard so you can paste it into the ⌘⇧G go-to-folder dialog")
            }

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Text("1.  Click the  +  button under the permission list.")
                    .help("Step 1 — the + button is at the bottom of the allowed-apps list in Privacy & Security")
                Text("2.  Press  ⌘⇧G , paste the path above, press Return.")
                    .help("Step 2 — the go-to-folder shortcut lets you jump straight to the copied path")
                Text("3.  Select “\(bundleFileName)”, click Open.")
                    .help("Step 3 — confirm the selection so macOS adds the bundle to the list")
                Text("4.  Turn its switch ON.")
                    .help("Step 4 — the switch must be on (blue) for the permission to take effect")
            }
            .font(DesignTokens.TypeRamp.instruction)
            .foregroundStyle(DesignTokens.Text.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, DesignTokens.Spacing.xs)
    }

    // MARK: - Troubleshooting

    /// macOS binds a permission grant to a specific version of the app's code
    /// signature. After the app updates — or if a grant goes stale — the switch
    /// can read "on" while the current build is still denied, until the user
    /// toggles it off and on again. Collapsed by default; the Screen Recording
    /// row carries the primary "Restart to finish" action (U10).
    @ViewBuilder
    private var troubleshooting: some View {
        DisclosureGroup(isExpanded: $troubleshootingExpanded) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s) {
                Text("Already in the list but still not working? Select the old entry and click  −  to remove it first — it may point to a previous copy of the app. Then add it fresh with the steps above.")
                    .foregroundStyle(DesignTokens.Text.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("A stale entry (pointing at an old build) can silently fail even when the switch looks on — remove and re-add it")
                Text("Screen Recording only takes effect after a restart, and a grant can go stale after the app updates. Quit and reopen — or in System Settings toggle the permission OFF and back ON to re-authorize it.")
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("Screen Recording is checked at launch, so a newly granted toggle needs a restart to register")
                Button {
                    relaunchApp()
                } label: {
                    Label("Quit & Reopen", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("onboardingQuitReopenButton")
                .help("Quit this app and immediately launch a fresh copy so a new Screen Recording grant takes effect")
            }
            .font(DesignTokens.TypeRamp.instruction)
            .padding(.top, DesignTokens.Spacing.s)
        } label: {
            Label("Switched on but still blocked?", systemImage: "arrow.triangle.2.circlepath")
                .font(DesignTokens.TypeRamp.section)
                .help("A grant can read “on” yet still be denied after an app update — this is how to recover")
        }
        .padding(DesignTokens.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
                .fill(DesignTokens.Status.warning.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.small, style: .continuous)
                .strokeBorder(DesignTokens.Status.warning.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - Permission row

    @ViewBuilder
    private func permissionRow(
        icon: String, title: String, description: String,
        granted: Bool,
        actionTitle: String, action: @escaping () -> Void,
        needsRestart: Bool
    ) -> some View {
        HStack(spacing: DesignTokens.Spacing.m) {
            Image(systemName: icon)
                .font(.title2)
                .frame(width: 32)
                .foregroundStyle(granted ? DesignTokens.Status.success : DesignTokens.Text.secondary)
                .accessibilityHidden(true)
                .help(granted ? "This permission is granted — a green check means you’re all set" : "This permission is still missing — click the button to open the relevant System Settings pane")

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Text(title).font(DesignTokens.TypeRamp.section)
                    .help("The macOS privacy category this row grants")
                Text(description)
                    .font(DesignTokens.TypeRamp.instruction)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("What the app can do once this permission is on")
            }

            Spacer(minLength: DesignTokens.Spacing.s)

            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(DesignTokens.Text.success)
                    .font(DesignTokens.TypeRamp.instruction)
                    .labelStyle(.titleAndIcon)
                    .help("macOS confirmed this permission is active for the current app build")
            } else {
                VStack(alignment: .trailing, spacing: DesignTokens.Spacing.xs) {
                    Text("Not granted")
                        .font(DesignTokens.TypeRamp.instruction)
                        .foregroundStyle(DesignTokens.Text.secondary)
                    if needsRestart {
                        // Screen Recording was toggled in System Settings but this
                        // process still reads "denied": macOS applies the grant on
                        // the next launch, so the restart is the primary action (U10).
                        Button {
                            relaunchApp()
                        } label: {
                            Label("Restart to finish", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("onboardingRestartToFinishButton")
                        .help("Granted it in System Settings? Quit and reopen so macOS applies the Screen Recording grant")
                        Button(actionTitle, action: action)
                            .buttonStyle(.link)
                            .controlSize(.small)
                            .help("Opens System Settings at the right pane so you can flip this permission on")
                    } else {
                        Button(actionTitle, action: action)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("Opens System Settings at the right pane so you can flip this permission on")
                    }
                }
            }
        }
        .padding(.vertical, DesignTokens.Spacing.xs)
        .accessibilityElement(children: .contain)
    }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
