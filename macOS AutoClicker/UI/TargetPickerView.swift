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
    /// The system-picker session: what the user chose in this launch.
    @ObservedObject private var picker: PickerCapture
    #if !MAS
    /// macOS 13 only, where there is no system picker.
    @State private var windows: [CapturedWindow] = []
    #endif
    @State private var pickingRegion = false
    /// The system picker is open.
    @State private var choosing = false
    /// The picker has been open for a while without an answer (macOS may be showing
    /// its "Currently Sharing" panel instead of the chooser).
    @State private var stalled = false

    init(appState: AppState) {
        self.appState = appState
        _picker = ObservedObject(wrappedValue: appState.picker)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.s) {
            // D29: segmented pickers on macOS render text only, so no icons.
            Picker("Target type", selection: selectedKindBinding) {
                #if !MAS
                Text("iPhone Mirroring").tag(TargetKind.iphoneMirroring)
                #endif
                Text("Window").tag(TargetKind.window)
                Text("Region").tag(TargetKind.region)
                Text("Full Screen").tag(TargetKind.fullScreen)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("targetPicker")
            .help(Self.pickerHelp)

            // D18: the detail row has a fixed height so the header never
            // changes size when the segment changes.
            detailRow
                .frame(maxWidth: .infinity, minHeight: Self.detailHeight, maxHeight: Self.detailHeight, alignment: .topLeading)
        }
        #if !MAS
        .onAppear { if !PickerCapture.pickerAvailable { refreshWindows() } }
        #endif
    }

    #if MAS
    private static let pickerHelp = "What to watch. Window: one app window you choose. Region: a rectangle you draw on the screen. Full Screen: a whole display."
    #else
    private static let pickerHelp = "What to watch. iPhone Mirroring: the phone window. Window: one app window you choose. Region: a rectangle you draw on the screen. Full Screen: a whole display."
    #endif

    /// Two caption lines or one control row.
    private static let detailHeight = DesignTokens.Spacing.xl + DesignTokens.Spacing.s

    @ViewBuilder
    private var detailRow: some View {
        switch selectedKind {
        case .iphoneMirroring:
            // Direct download only. The phone window is just a window the user picks.
            pickRow(buttonTitle: "Choose Window…", identifier: "chooseWindowButton",
                    help: "Open the macOS picker and click the iPhone Mirroring window. Enables the phone-only Open app and Close app actions.")

        case .window:
            #if !MAS
            if !PickerCapture.pickerAvailable {
                legacyWindowRow
            } else {
                pickRow(buttonTitle: "Choose Window…", identifier: "chooseWindowButton",
                        help: "Open the macOS picker and click the window to watch. macOS asks again each time the app starts.")
            }
            #else
            pickRow(buttonTitle: "Choose Window…", identifier: "chooseWindowButton",
                    help: "Open the macOS picker and click the window to watch. macOS asks again each time the app starts.")
            #endif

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
                .help("Drag a rectangle over any part of the screen. The app only looks at that area.")
                if PickerCapture.pickerAvailable {
                    chooseButton(title: "Choose Display…", identifier: "chooseDisplayButton",
                                 help: "Open the macOS picker and click the display that holds the region. macOS asks again each time the app starts.")
                }
                Group {
                    if pickingRegion {
                        Text("Drag over the area to capture, then release. Press Esc to cancel.")
                    } else if case .region(let r) = appState.settings.target {
                        Text(formatRect(r) + (PickerCapture.pickerAvailable ? " — " + pickStatus : ""))
                            .help("The area being watched: its top-left corner, then its width × height, in points")
                    }
                }
                .font(.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
                .lineLimit(2)
            }

        case .fullScreen:
            if PickerCapture.pickerAvailable {
                pickRow(buttonTitle: "Choose Display…", identifier: "chooseDisplayButton",
                        help: "Open the macOS picker and click the display to watch. macOS asks again each time the app starts.")
            } else {
                Picker("Display", selection: displaySelectionBinding) {
                    ForEach(activeDisplays, id: \.self) { did in
                        Text(displayName(did)).tag(did)
                    }
                }
                .help("Which screen to watch, when you have more than one")
            }
        }
    }

    /// The button that opens the macOS picker for this target.
    private func chooseButton(title: String, identifier: String, help: String) -> some View {
        Button {
            if choosing { picker.cancelPicking() } else { choose() }
        } label: {
            Label(choosing ? (stalled ? "Cancel and retry" : "Waiting for the picker…") : title,
                  systemImage: "macwindow.badge.plus")
        }
        .buttonStyle(.bordered)
        .disabled(choosing && !stalled)
        .accessibilityIdentifier(identifier)
        .help(help)
    }

    /// Choose button plus one line saying what is picked (or that it must be picked again).
    private func pickRow(buttonTitle: String, identifier: String, help: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.m) {
            chooseButton(title: buttonTitle, identifier: identifier, help: help)
            Text(pickStatus)
                .font(.caption)
                .foregroundStyle(DesignTokens.Text.secondary)
                .lineLimit(2)
                .accessibilityIdentifier("pickStatus")
                .help("What the app watches. macOS forgets the choice when the app quits, so choose it again after a restart.")
        }
    }

    /// What is picked now, or what to do about the saved target.
    private var pickStatus: String {
        let target = appState.settings.target
        if choosing && stalled {
            return "No picker yet? If macOS shows “Currently Sharing” for this app, click Stop Sharing there, then press Cancel and retry."
        }
        if target.isUnconfigured {
            return "No window chosen yet — pick the one to watch before pressing Start."
        }
        if !picker.needsPicking(for: target), let p = picker.picked {
            return "Watching: " + (p.kind == .display ? displayName(p.displayID) : p.summary)
        }
        switch target {
        case .iphoneMirroring:
            return "Choose the iPhone Mirroring window. macOS forgets the choice when the app quits."
        case .window(let owner, _):
            return "“\(owner)” is saved, but macOS forgets the choice when the app quits. Choose it again."
        case .region:
            return "Choose the display that holds the region."
        case .fullScreen(let did):
            return "\(displayName(did)) is saved. Choose it again: macOS forgets the choice when the app quits."
        }
    }

    /// The macOS picker for what the current target needs.
    private func choose() {
        guard !choosing else { return }
        Task { @MainActor in
            choosing = true
            stalled = false
            defer { choosing = false; stalled = false }
            let watchdog = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if !Task.isCancelled { stalled = true }
            }
            defer { watchdog.cancel() }
            _ = await appState.choosePickerContent()
        }
    }

    #if !MAS
    /// macOS 13 only: no system picker exists, so the open windows are listed.
    private var legacyWindowRow: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack {
                Picker("Window", selection: windowSelectionBinding) {
                    Text("Choose a window…").tag(Optional<CapturedWindow>.none)
                    ForEach(filteredWindows) { w in
                        Text(displayName(w)).tag(Optional(w))
                    }
                }
                .help("Choose the app window to watch. Only windows that are open and visible are listed.")
                Button {
                    refreshWindows()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh Window List")
                .help("Look for open windows again, for example after you open the app you want")
            }
            if windowSelectionBinding.wrappedValue == nil {
                Text(appState.settings.target.isUnconfigured
                     ? "No window chosen yet — pick the one to watch before pressing Start."
                     : "That window isn't open right now — pick another or refresh the list.")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
        }
    }
    #endif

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

    #if !MAS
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

    #endif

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

    #if !MAS
    private var filteredWindows: [CapturedWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return windows.filter { $0.ownerPID != ownPID }
    }
    #endif

    private var activeDisplays: [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var actual: UInt32 = 0
        CGGetActiveDisplayList(8, &ids, &actual)
        return Array(ids.prefix(Int(actual)))
    }

    #if !MAS
    private func refreshWindows() {
        windows = LegacyCapture.listWindows()
    }
    #endif

    /// U24: the display's localized name ("Built-in Retina Display").
    private func displayName(_ id: CGDirectDisplayID) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id
        }
        return screen?.localizedName ?? "Display \(id)"
    }

    #if !MAS
    private func displayName(_ w: CapturedWindow) -> String {
        if w.windowName.isEmpty {
            return w.ownerName
        }
        return "\(w.ownerName) — \(w.windowName)"
    }
    #endif

    private func formatRect(_ r: CGRect) -> String {
        String(format: "(%.0f, %.0f) %.0f×%.0f", r.origin.x, r.origin.y, r.width, r.height)
    }
}
