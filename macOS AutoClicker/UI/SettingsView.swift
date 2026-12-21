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
                #if MAS
                LabeledContent("Mouse Control") {
                    permissionPill(granted: accessibilityGranted)
                        .help("Lets the app move the pointer and click for you. Turn Mouse Control on in macOS Privacy settings.")
                }
                #else
                LabeledContent("Accessibility") {
                    permissionPill(granted: accessibilityGranted)
                        .help("Lets the app click for you in other windows. Turn it on in macOS Privacy settings.")
                }
                #endif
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
                .help("A shortcut that starts or stops the automation from any app, without switching to this window")
            Text("Start or stop automation from anywhere on your Mac. This is also your emergency stop while another app has focus. The default is \(HotkeyDisplay.standard).")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .help("Pressing this shortcut starts or stops the automation, even while another app is in front")
            KeyboardShortcuts.Recorder("Toggle automation:", name: .toggleAutomation)
                .help("Click here, then press the keys you want to use as the start/stop shortcut")
            Button("Reset to default") { KeyboardShortcuts.reset(.toggleAutomation) }
                .controlSize(.small)
                .help("Go back to the original shortcut, \(HotkeyDisplay.standard)")
            Text("Inside the app, ⌘. also stops a running automation.")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
            Spacer()
        }
        .padding(DesignTokens.Spacing.l)
    }

    private func probePermissions() {
        DispatchQueue.global(qos: .userInitiated).async {
            let ax = ClickExecutor.hasAccessibilityPermission
            DispatchQueue.main.async {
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
                .help(granted ? "macOS allows this" : "macOS is still blocking this")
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
