//
//  SettingsView.swift
//  macOS AutoClicker
//
//  App-wide preferences only: permission status (live) and the global
//  hotkey recorder (KeyboardShortcuts). Per-project options (match method,
//  monitor interval, threshold, cursor restore) live in the main window's
//  project options popover, not here (D20 / U27).
//

import SwiftUI
import KeyboardShortcuts

struct SettingsView: View {
    @ObservedObject var appState: AppState

    /// Live permission state. Probed off the main thread (TCC calls can block)
    /// and refreshed every 2 s plus on app activation (U31).
    @State private var screenRecordingGranted = false
    @State private var accessibilityGranted = false

    var body: some View {
        TabView {
            generalTab.tabItem { Label("General", systemImage: "gearshape") }
            hotkeyTab.tabItem { Label("Hotkey", systemImage: "keyboard") }
        }
        .frame(minWidth: 460, idealWidth: 480, minHeight: 300)
        .onAppear(perform: probePermissions)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            probePermissions()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            probePermissions()
        }
    }

    @ViewBuilder
    private var generalTab: some View {
        Form {
            Section("Privacy") {
                LabeledContent("Screen Recording") {
                    permissionPill(granted: screenRecordingGranted)
                        .help("Required to capture the target window or region — check this is granted before running")
                }
                LabeledContent("Accessibility") {
                    permissionPill(granted: accessibilityGranted)
                        .help("Required to send synthetic clicks — the app can’t interact with other windows without it")
                }
                Button("Open System Settings → Privacy & Security") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(DesignTokens.TypeRamp.instruction)
                .help("Jump straight to the macOS Privacy & Security pane to review or grant permissions")
            }

            Section("Project options") {
                Text("Match method, monitor interval and the other per-project options are in the Project Options popover in the main window’s toolbar.")
                    .font(DesignTokens.TypeRamp.instruction)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .padding(DesignTokens.Spacing.l)
    }

    @ViewBuilder
    private var hotkeyTab: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.l) {
            Text("Global Hotkey")
                .font(DesignTokens.TypeRamp.section)
                .help("A keyboard shortcut that starts or stops automation from any app, without switching to this window")
            Text("Start or stop automation from anywhere on your Mac. This is also your emergency stop while another app has focus. The default is \(HotkeyDisplay.standard).")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help("Once recorded, pressing the combo toggles the engine even when this app is in the background")
            KeyboardShortcuts.Recorder("Toggle automation:", name: .toggleAutomation)
                .help("Click here and press the key combo you want to assign as the global start/stop shortcut")
            Button("Reset to default") { KeyboardShortcuts.reset(.toggleAutomation) }
                .controlSize(.small)
                .help("Restore the default shortcut")
            Text("Inside the app, ⌘. also stops a running automation.")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
            Spacer()
        }
        .padding(DesignTokens.Spacing.l)
    }

    private func probePermissions() {
        DispatchQueue.global(qos: .userInitiated).async {
            let sr = ScreenCapture.hasScreenRecordingPermission
            let ax = ClickExecutor.hasAccessibilityPermission
            DispatchQueue.main.async {
                screenRecordingGranted = sr
                accessibilityGranted = ax
            }
        }
    }

    @ViewBuilder
    private func permissionPill(granted: Bool) -> some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(granted ? DesignTokens.Status.success : DesignTokens.Status.warning)
                .help(granted ? "Granted — this permission is active" : "Not granted — open System Settings to enable it")
            Text(granted ? "Granted" : "Not granted")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(granted ? DesignTokens.Text.success : DesignTokens.Text.warning)
                .help(granted ? "macOS allows this capability" : "macOS is still blocking this capability")
        }
        .accessibilityElement(children: .combine)
    }
}

/// Human-readable forms of the global toggle shortcut (e.g. "⌃⌥⌘S").
enum HotkeyDisplay {
    /// The shortcut the user has right now (may be rebound or cleared).
    @MainActor static var current: String {
        KeyboardShortcuts.Name.toggleAutomation.shortcut?.description ?? "not set"
    }
    /// The shortcut the app ships with.
    @MainActor static var standard: String {
        KeyboardShortcuts.Name.toggleAutomation.defaultShortcut?.description ?? "not set"
    }
}
