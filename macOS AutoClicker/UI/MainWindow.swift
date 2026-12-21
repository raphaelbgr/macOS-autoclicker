//
//  MainWindow.swift
//  macOS AutoClicker
//
//  Root shell. Uses HSplitView (sidebar | detail) instead of
//  NavigationSplitView for reliable rendering across macOS 13+.
//

import SwiftUI

struct MainWindow: View {
    @ObservedObject var appState: AppState
    @State private var showOnboarding = false
    /// Project name pending deletion; non-nil presents the confirmation dialog.
    @State private var pendingDelete: String?
    /// Project being renamed (old name) and its edit buffer / validation text.
    @State private var renaming: String?
    @State private var renameText = ""
    @State private var renameProblem: String?
    @State private var showOptions = false
    /// True when a required permission is missing but onboarding was skipped.
    @State private var permissionsMissing = false

    /// Smallest widths of the two body columns; the detail pane must be at
    /// least their sum or its content is clipped at the 1100 pt window minimum.
    private enum Layout {
        static let timelineMinWidth = DesignTokens.Size.similarityBar * 2 + DesignTokens.Spacing.xl * 6
        static let previewMinWidth = DesignTokens.Size.similarityBar + DesignTokens.Spacing.xl * 5
        /// Header: 4-segment target picker (about 520 pt) + status column + padding.
        /// Extra room the status pill needs over a bar-wide pill (it is `statusPillMaxWidth` wide).
        static let statusPillMaxWidth: CGFloat = 260
        static let statusPillExtra = statusPillMaxWidth - DesignTokens.Size.similarityBar
        static let headerMinWidth = DesignTokens.Size.similarityBar * 4 + DesignTokens.Spacing.xl * 5 + statusPillExtra
        static let detailMinWidth = max(timelineMinWidth + previewMinWidth, headerMinWidth)
    }

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 200, idealWidth: 240, maxWidth: 400)
            detail
                .frame(minWidth: Layout.detailMinWidth, minHeight: 400)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("mainWindow")
        // First-launch permission onboarding. Rendered as an in-tree overlay
        // (NOT a `.sheet`) because the sheet presentation path is unreliable
        // under XCUITest — the host window may not composite, leaving the
        // sheet (and its buttons) inaccessible. Embedding onboarding in the
        // window's own view tree guarantees XCUITest can see both the window
        // and the onboarding controls.
        .overlay {
            if showOnboarding {
                onboardingOverlay
            }
        }
        .onAppear {
            if !AppPersistence.current.defaults.bool(forKey: AppPersistence.onboardingKey) {
                showOnboarding = true
            }
            refreshPermissionGate()
        }
        // Re-check the live permission state every 2s. If either required
        // permission is missing, surface the onboarding dialog again — the app
        // can't capture or click without them. Suppressed under UI tests so the
        // deterministic launch-argument flow stays in control.
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            refreshPermissionGate()
        }
        // D08: window title is the project; Start/Stop and Add Action live in
        // the toolbar (one control each, so accessibility identifiers are unique).
        .navigationTitle(appState.selectedProjectName ?? "No Project Selected")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    if appState.automationRunning {
                        appState.stopAutomation()
                    } else {
                        appState.startAutomation()
                    }
                } label: {
                    Label(appState.automationRunning ? "Stop" : "Start",
                          systemImage: appState.automationRunning ? "stop.fill" : "play.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .tint(appState.automationRunning ? DesignTokens.Status.error : DesignTokens.Status.go)
                .disabled(appState.selectedProjectName == nil)
                .accessibilityIdentifier("startStopButton")
                .help(appState.automationRunning ? "Stop watching the screen (⌘. or ⌃⌥⌘S)" : "Start watching the screen and firing your actions (⌘R)")

                Button {
                    appState.presentAddAction()
                } label: {
                    Label("Add Action", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(appState.selectedProjectName == nil)
                .accessibilityIdentifier("addActionButton")
                .help("Add a new action to this project (⌘↩)")
            }
        }
        .confirmationDialog(
            "Delete “\(pendingDelete ?? "")”?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            // tooltip-exempt: confirmation-dialog buttons never show tooltips
            Button("Delete Project", role: .destructive) {
                if let name = pendingDelete {
                    appState.deleteProject(name)
                }
                pendingDelete = nil
            }
            // tooltip-exempt: confirmation-dialog buttons never show tooltips
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("This permanently removes the project, its actions, and its screenshots from this Mac. Export it first if you want a backup.")
        }
        .sheet(isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            renameSheet
        }
    }

    /// True when launched by the XCUITest suite. The permission gate is
    /// suppressed here so tests drive onboarding purely via launch arguments.
    private var isUITest: Bool {
        AppPersistence.current.isUITest
    }

    /// Query the live permission state off the main thread; if either required
    /// permission is missing, show the onboarding dialog. Never hides it (the
    /// user dismisses via Done/Skip once granted) and never runs under UI tests.
    private func refreshPermissionGate() {
        guard !isUITest else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let granted = ClickExecutor.hasAccessibilityPermission
            DispatchQueue.main.async {
                permissionsMissing = !granted
                // U11: once skipped this session, don't re-show the blocking
                // card; the banner offers a way back instead.
                if !granted && !PermissionGate.sessionSkipped { showOnboarding = true }
            }
        }
    }

    // MARK: - Onboarding overlay

    /// Dimming layer + onboarding card, layered over the main HSplitView.
    /// Part of the window's own view tree (not a sheet) so it renders
    /// deterministically under XCUITest.
    @ViewBuilder
    private var onboardingOverlay: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .help("The setup card is open. Turn on both permissions to continue, or choose Skip for now.")
            PermissionOnboardingSheet(appState: appState, isPresented: $showOnboarding)
                .frame(maxWidth: 480)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DesignTokens.Spacing.s) {
                Text("Projects")
                    .font(DesignTokens.TypeRamp.section)
                    .help("Your projects. Each one keeps its own list of actions and settings.")
                Spacer()
                Button {
                    appState.importProject()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Import Project")
                .accessibilityIdentifier("importProjectButton")
                .help("Import a project: choose a project folder or a single timeline (.json) file")
                Button {
                    appState.newProject()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("New Project")
                .accessibilityIdentifier("newProjectButton")
                .help("Create a new, empty project")
                HelpButton(guide: .projects, tooltip: "Open the help guide for projects")
            }
            .padding(.horizontal, DesignTokens.Spacing.m)
            .padding(.vertical, DesignTokens.Spacing.s)

            Divider()

            // D21: native sidebar list — arrow keys, type-select, VoiceOver
            // selected state and vibrancy come for free.
            List(selection: selectionBinding) {
                ForEach(appState.projects) { project in
                    sidebarRow(project)
                }
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("projectList")
            .overlay {
                if appState.projects.isEmpty {
                    Text("No projects yet")
                        .font(.caption)
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .help("Use the + button above to create your first project")
                }
            }
        }
    }

    private var selectionBinding: Binding<String?> {
        Binding(
            get: { appState.selectedProjectName },
            set: { newValue in
                if let newValue, newValue != appState.selectedProjectName {
                    appState.selectProject(newValue)
                }
            }
        )
    }

    private func beginRename(_ name: String) {
        renameText = name
        renameProblem = nil
        renaming = name
    }

    private func commitRename() {
        guard let old = renaming else { return }
        if let problem = appState.renameProject(old, to: renameText) {
            renameProblem = problem
        } else {
            renaming = nil
        }
    }

    private var renameSheet: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.m) {
            Text("Rename Project")
                .font(DesignTokens.TypeRamp.section)
            TextField("Project name", text: $renameText)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("renameProjectField")
                .help("Type the new name for this project, then press Return")
                .onSubmit { commitRename() }
                .onChange(of: renameText) { new in
                    renameProblem = renaming.flatMap { appState.renameProblem(for: new, from: $0) }
                }
            Text(renameProblem ?? " ")
                .font(.caption)
                .foregroundStyle(DesignTokens.Text.error)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { renaming = nil }
                    .keyboardShortcut(.cancelAction)
                    .help("Close without renaming")
                Button("Rename") { commitRename() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(renaming.flatMap { appState.renameProblem(for: renameText, from: $0) } != nil)
                    .accessibilityIdentifier("renameProjectConfirm")
                    .help("Save the new name")
            }
        }
        .padding(DesignTokens.Spacing.l)
        .frame(width: DesignTokens.Size.similarityBar * 2)
    }

    @ViewBuilder
    private func sidebarRow(_ project: Project) -> some View {
        Label(project.name, systemImage: "folder")
            .lineLimit(1)
            .tag(project.name)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count: 2).onEnded { beginRename(project.name) })
            .accessibilityIdentifier("sidebarProjectRow")
            .help("Click to open this project. Double-click to rename it. Right-click for more choices.")
            .contextMenu {
                Button {
                    beginRename(project.name)
                } label: {
                    Label("Rename…", systemImage: "pencil")
                }
                .help("Change this project’s name")
                Button {
                    appState.selectProject(project.name)
                    appState.exportProject()
                } label: {
                    Label("Export Project…", systemImage: "square.and.arrow.up")
                }
                .help("Save a copy of this project, with its screenshots, in a folder you choose")
                Divider()
                Button(role: .destructive) {
                    pendingDelete = project.name
                } label: {
                    Label("Delete Project…", systemImage: "trash")
                }
                .help("Delete this project from this Mac (you are asked to confirm first)")
            }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let name = appState.selectedProjectName {
            VStack(spacing: 0) {
                if permissionsMissing && !showOnboarding {
                    permissionBanner
                    Divider()
                }
                headerStrip(name: name)
                Divider()
                bodySplit
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .sheet(isPresented: $appState.presentingAddAction) {
                ActionEditorSheet(appState: appState, isPresented: $appState.presentingAddAction, editIndex: nil)
            }
        } else {
            VStack(spacing: DesignTokens.Spacing.m) {
                Image(systemName: "tray")
                    .font(.system(size: DesignTokens.Size.emptyIcon))
                    .foregroundStyle(DesignTokens.Text.secondary)
                Text("No project selected")
                    .font(.title3)
                Text("Create a project from the sidebar to get started.")
                    .foregroundStyle(DesignTokens.Text.secondary)
                Button("New Project") { appState.newProject() }
                    .buttonStyle(.borderedProminent)
                    .help("Create your first project to start adding actions")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func headerStrip(name: String) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.l) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s) {
                Text(name)
                    .font(DesignTokens.TypeRamp.pageTitle)
                    .lineLimit(1)
                    .accessibilityIdentifier("headerProjectTitle")
                    .onTapGesture(count: 2) { beginRename(name) }
                    .help("The currently open project — double-click to rename")
                TargetPickerView(appState: appState)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: DesignTokens.Spacing.s) {
                statusPill
                    .help("What the app is doing right now: \(appState.status)")
                Button {
                    showOptions.toggle()
                } label: {
                    Label("Project Options", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("projectOptionsButton")
                .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                    ProjectOptionsView(appState: appState)
                }
                .help("Project options: how screens are compared, how often to look, how long to wait after a click, and when to stop on its own")
                HelpButton(guide: .chooseTarget, tooltip: "Open the help guide for choosing what to watch")
                savedIndicator
            }
        }
        .padding(DesignTokens.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    /// U11: non-blocking reminder after "Skip for now".
    private var permissionBanner: some View {
        HStack(spacing: DesignTokens.Spacing.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(DesignTokens.Status.warning)
                .accessibilityHidden(true)
            Text("Permissions missing — capture and clicking won't work until they are granted.")
                .font(.caption)
                .foregroundStyle(DesignTokens.Text.warning)
            Spacer()
            Button("Fix") { showOnboarding = true }
                .controlSize(.small)
                .accessibilityIdentifier("fixPermissionsButton")
                .help("Reopen the permission setup card")
        }
        .padding(.horizontal, DesignTokens.Spacing.l)
        .padding(.vertical, DesignTokens.Spacing.s)
        .background(.bar)
        .accessibilityIdentifier("permissionBanner")
    }

    /// U30: autosave is visible.
    private var savedIndicator: some View {
        Group {
            if let saved = appState.lastSavedAt {
                Text("Saved \(saved.formatted(date: .omitted, time: .standard))")
            } else {
                Text("Changes save automatically")
            }
        }
        .font(.caption)
        .foregroundStyle(DesignTokens.Text.secondary)
        .accessibilityIdentifier("savedIndicator")
        .help("Your project is saved after every change. There is nothing to save yourself.")
    }

    private var bodySplit: some View {
        HSplitView {
            TimelineView(appState: appState)
                .frame(minWidth: Layout.timelineMinWidth, minHeight: 200)
            VStack(spacing: 0) {
                LivePreviewView(appState: appState)
                    .frame(maxWidth: .infinity, minHeight: 150, idealHeight: 250)
                Divider()
                LogView(appState: appState)
                    .frame(maxWidth: .infinity, minHeight: 100, idealHeight: 180)
            }
            .frame(minWidth: Layout.previewMinWidth, minHeight: 200)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// D07: the single status display — Idle / Running / Matched / Error.
    private var statusPill: some View {
        let kind = appState.statusKind
        let symbol: String
        let tint: Color
        switch kind {
        case .idle:    symbol = "pause.circle";               tint = DesignTokens.Text.secondary
        case .running: symbol = "play.circle.fill";           tint = DesignTokens.Status.go
        case .matched: symbol = "checkmark.circle.fill";      tint = Color.accentColor
        case .error:   symbol = "exclamationmark.triangle.fill"; tint = DesignTokens.Text.error
        }
        return HStack(spacing: DesignTokens.Spacing.xs + DesignTokens.Spacing.xs / 2) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(appState.statusLabel)
                .font(.caption)
                .foregroundStyle(kind == .error ? DesignTokens.Text.error : DesignTokens.Text.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, DesignTokens.Spacing.m)
        .padding(.vertical, DesignTokens.Spacing.xs + DesignTokens.Spacing.xs / 2)
        .background(Capsule().fill(.regularMaterial))
        .frame(maxWidth: Layout.statusPillMaxWidth, alignment: .trailing)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("statusPill")
        .help(appState.status)
    }
}

/// U27: per-project capture options, moved out of the Settings window.
private struct ProjectOptionsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.m) {
            Text("Project Options")
                .font(DesignTokens.TypeRamp.section)
            // Columns form: labels share one trailing-aligned column, so every
            // slider and control starts at the same x.
            Form {
            LabeledContent("Match method") {
                Picker("Match method", selection: matchMethodBinding) {
                    Text("Overall look (tolerant)").tag(MatchMethod.featurePrint)
                    Text("Exact pixels (strict)").tag(MatchMethod.ssim)
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
                .help("“Overall look” forgives small shifts and changes. “Exact pixels” needs the screen to match your screenshot almost pixel for pixel.")
            }
            LabeledContent("Capture interval") {
                HStack {
                    Slider(value: intervalBinding, in: 100...2000, step: 50)
                        .frame(width: DesignTokens.Size.similarityBar)
                        .help("How often the app looks at the screen, in milliseconds. 500 ms means twice a second. A lower number reacts faster but uses more of your Mac’s power.")
                    Text("\(appState.settings.monitorIntervalMs) ms")
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .frame(width: DesignTokens.Spacing.xl * 3, alignment: .trailing)
                }
            }
            LabeledContent("Default exactness") {
                HStack {
                    Slider(value: thresholdBinding, in: 0.5...1.0, step: 0.05)
                        .frame(width: DesignTokens.Size.similarityBar)
                        .help("How strict new actions start out, from 50% to 100%. You can still change it for each action.")
                    Text("\(Int(appState.settings.threshold * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .frame(width: DesignTokens.Spacing.xl * 3, alignment: .trailing)
                }
            }
            LabeledContent("Wait after each click") {
                HStack {
                    Slider(value: cooldownBinding, in: 100...10_000, step: 100)
                        .frame(width: DesignTokens.Size.similarityBar)
                        .help("After a screen-match action fires, wait this long before it can fire again. An action can set its own wait.")
                    Text("\(appState.settings.cooldownMs) ms")
                        .monospacedDigit()
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .frame(width: DesignTokens.Spacing.xl * 3, alignment: .trailing)
                }
            }
            stopLimitRow("Stop after clicks", unit: "clicks", value: stopFiresBinding, defaultValue: 10, range: 1...100_000,
                         identifier: "stopAfterFires",
                         help: "Stop on its own after this many actions have fired. A chain of follow-up actions counts as one.")
            stopLimitRow("Stop after time", unit: "seconds", value: stopSecondsBinding, defaultValue: 60, range: 1...86_400,
                         identifier: "stopAfterSeconds",
                         help: "Stop on its own after it has been running this many seconds")
            Toggle("Restore cursor after each click", isOn: backgroundBinding)
                .help("The pointer jumps to the click spot, clicks, then returns to where it was, so your mouse does not seem to move")
            }
            .formStyle(.columns)
        }
        .padding(DesignTokens.Spacing.l)
    }

    private var matchMethodBinding: Binding<MatchMethod> {
        Binding(
            get: { appState.settings.matchMethod },
            set: { v in var s = appState.settings; s.matchMethod = v; appState.setSettings(s) }
        )
    }

    /// Optional limit: a toggle that sets/clears the value plus a stepper.
    private func stopLimitRow(_ title: String, unit: String, value: Binding<Int?>, defaultValue: Int,
                              range: ClosedRange<Int>, identifier: String, help: String) -> some View {
        HStack {
            Toggle(title, isOn: Binding(
                get: { value.wrappedValue != nil },
                set: { value.wrappedValue = $0 ? defaultValue : nil }
            ))
            .accessibilityIdentifier(identifier + "Toggle")
            .help(help)
            Spacer()
            if let current = value.wrappedValue {
                Stepper(value: Binding(get: { current }, set: { value.wrappedValue = $0 }), in: range) {
                    Text("\(current) \(unit)").monospacedDigit()
                }
                .accessibilityIdentifier(identifier + "Stepper")
                .help("Make the limit larger or smaller")
            }
        }
        .help(help)
    }

    private var cooldownBinding: Binding<Double> {
        Binding(
            get: { Double(appState.settings.cooldownMs) },
            set: { v in var s = appState.settings; s.cooldownMs = Int(v); appState.setSettings(s) }
        )
    }

    private var stopFiresBinding: Binding<Int?> {
        Binding(
            get: { appState.settings.stopAfterFires },
            set: { v in var s = appState.settings; s.stopAfterFires = v; appState.setSettings(s) }
        )
    }

    private var stopSecondsBinding: Binding<Int?> {
        Binding(
            get: { appState.settings.stopAfterSeconds },
            set: { v in var s = appState.settings; s.stopAfterSeconds = v; appState.setSettings(s) }
        )
    }

    private var thresholdBinding: Binding<Double> {
        Binding(
            get: { appState.settings.threshold },
            set: { v in var s = appState.settings; s.threshold = v; appState.setSettings(s) }
        )
    }

    private var backgroundBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.backgroundClick },
            set: { v in var s = appState.settings; s.backgroundClick = v; appState.setSettings(s) }
        )
    }

    private var intervalBinding: Binding<Double> {
        Binding(
            get: { Double(appState.settings.monitorIntervalMs) },
            set: { v in var s = appState.settings; s.monitorIntervalMs = Int(v); appState.setSettings(s) }
        )
    }
}
