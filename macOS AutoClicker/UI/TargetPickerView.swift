//
//  TargetPickerView.swift
//  macOS AutoClicker
//
//  Lets the user pick what the active project targets: a window, a screen
//  region, a full display, or the iPhone Mirroring preset.
//

import SwiftUI
import CoreGraphics
import AppKit

struct TargetPickerView: View {
    @ObservedObject var appState: AppState
    @State private var windows: [CapturedWindow] = []
    @State private var pickingRegion = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s) {
            // D29: segmented pickers on macOS render text only, so no icons.
            Picker("Target type", selection: selectedKindBinding) {
                Text("iPhone Mirroring").tag(TargetKind.iphoneMirroring)
                Text("Window").tag(TargetKind.window)
                Text("Region").tag(TargetKind.region)
                Text("Full Screen").tag(TargetKind.fullScreen)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("targetPicker")
            .help("What to capture: iPhone Mirroring locks to that window and unlocks iOS commands; Window tracks one app window; Region is a drawn rectangle; Full Screen grabs the whole display")

            // D18: the detail row has a fixed height so the header never
            // changes size when the segment changes.
            detailRow
                .frame(maxWidth: .infinity, minHeight: Self.detailHeight, maxHeight: Self.detailHeight, alignment: .topLeading)
        }
        .onAppear { refreshWindows() }
    }

    /// Two caption lines or one control row.
    private static let detailHeight = DesignTokens.Spacing.xl + DesignTokens.Spacing.s

    @ViewBuilder
    private var detailRow: some View {
        switch selectedKind {
        case .iphoneMirroring:
            Text("Follows the iPhone Mirroring window. Enables the phone-only Open app and Close app actions.")
                .font(.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
                .lineLimit(2)
                .help("Special mode: detects the iPhone Mirroring window automatically and enables the Open app / Close app actions")

        case .window:
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack {
                    Picker("Window", selection: windowSelectionBinding) {
                        Text("Choose a window…").tag(Optional<CapturedWindow>.none)
                        ForEach(filteredWindows) { w in
                            Text(displayName(w)).tag(Optional(w))
                        }
                    }
                    .help("Pick which app window to capture — only currently open, on-screen windows are listed")
                    Button {
                        refreshWindows()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh Window List")
                    .help("Refresh window list")
                }
                if windowSelectionBinding.wrappedValue == nil {
                    Text(appState.settings.target.isUnconfigured
                         ? "No window chosen yet — pick the one to watch before pressing Start."
                         : "That window isn't open right now — pick another or refresh the list.")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
            }

        case .region:
            HStack(alignment: .top, spacing: DesignTokens.Spacing.m) {
                Button {
                    drawRegion()
                } label: {
                    Label(pickingRegion ? "Drag on screen…" : "Draw Region", systemImage: "crop")
                }
                .buttonStyle(.bordered)
                .disabled(pickingRegion)
                .accessibilityIdentifier("drawRegionButton")
                .help("Draw a rectangle over any part of the screen — only that area is captured each cycle")
                Group {
                    if pickingRegion {
                        Text("Drag over the area to capture, then release. Press Esc to cancel.")
                    } else if case .region(let r) = appState.settings.target {
                        Text(formatRect(r))
                            .font(.caption.monospaced())
                            .help("The captured rectangle’s origin (top-left) and size in screen pixels")
                    }
                }
                .font(.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
                .lineLimit(2)
            }

        case .fullScreen:
            Picker("Display", selection: displaySelectionBinding) {
                ForEach(activeDisplays, id: \.self) { did in
                    Text(displayName(did)).tag(did)
                }
            }
            .help("Which display to capture in full")
        }
    }

    /// U23: drawing is part of choosing Region — never a silent default.
    private func drawRegion() {
        Task {
            pickingRegion = true
            let rect = await RegionPicker.pick()
            pickingRegion = false
            if let rect {
                setTarget(.region(rect))
            }
        }
    }

    // MARK: - Helpers

    enum TargetKind: Hashable {
        case iphoneMirroring, window, region, fullScreen
    }

    private var selectedKind: TargetKind {
        switch appState.settings.target {
        case .iphoneMirroring: return .iphoneMirroring
        case .window:          return .window
        case .region:          return .region
        case .fullScreen:      return .fullScreen
        }
    }

    private var selectedKindBinding: Binding<TargetKind> {
        Binding(
            get: { pickingRegion ? .region : selectedKind },
            set: { newKind in
                let newTarget: TargetSpec
                switch newKind {
                case .iphoneMirroring: newTarget = .iphoneMirroring
                case .window:
                    // U25: no auto-pick; the user chooses the window.
                    newTarget = .window(owner: "", windowID: 0)
                case .region:
                    // D18/U23: don't fake a rectangle — ask for one now. If
                    // the user cancels, the previous target stays in force.
                    if selectedKind != .region { drawRegion() }
                    return
                case .fullScreen:
                    newTarget = .fullScreen(CGMainDisplayID())
                }
                setTarget(newTarget)
            }
        )
    }

    private var windowSelectionBinding: Binding<CapturedWindow?> {
        Binding(
            get: {
                if case .window(let owner, let wid) = appState.settings.target {
                    return windows.first(where: { $0.ownerName == owner && $0.windowID == wid })
                }
                return nil
            },
            set: { selected in
                if let selected {
                    setTarget(.window(owner: selected.ownerName, windowID: selected.windowID))
                }
            }
        )
    }

    private var displaySelectionBinding: Binding<CGDirectDisplayID> {
        Binding(
            get: {
                if case .fullScreen(let did) = appState.settings.target { return did }
                return CGMainDisplayID()
            },
            set: { did in setTarget(.fullScreen(did)) }
        )
    }

    private func setTarget(_ target: TargetSpec) {
        var s = appState.settings
        s.target = target
        appState.setSettings(s)
    }

    private var filteredWindows: [CapturedWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return windows.filter { $0.ownerPID != ownPID }
    }

    private var activeDisplays: [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var actual: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &actual)
        return Array(ids.prefix(Int(actual)))
    }

    private func refreshWindows() {
        windows = ScreenCapture.listWindows()
    }

    /// U24: the display's localized name ("Built-in Retina Display").
    private func displayName(_ id: CGDirectDisplayID) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id
        }
        return screen?.localizedName ?? "Display \(id)"
    }

    private func displayName(_ w: CapturedWindow) -> String {
        if w.windowName.isEmpty {
            return w.ownerName
        }
        return "\(w.ownerName) — \(w.windowName)"
    }

    private func formatRect(_ r: CGRect) -> String {
        String(format: "(%.0f, %.0f) %.0f×%.0f", r.origin.x, r.origin.y, r.width, r.height)
    }
}
