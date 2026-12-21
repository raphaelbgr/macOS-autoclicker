//
//  AppState.swift
//  macOS AutoClicker
//
//  Root observable state. Owns the active project, settings, timeline, and
//  the AutomationEngine. Views observe this and never touch the engine
//  directly.
//

import Foundation
import SwiftUI
import KeyboardShortcuts
import UniformTypeIdentifiers

@MainActor
final class AppState: ObservableObject {

    // MARK: - Project list

    @Published var projects: [Project] = []
    @Published var selectedProjectName: String?

    // MARK: - Active project state

    @Published var settings: ProjectSettings = .init()
    @Published var timeline: Timeline = .init()
    /// Live similarity scores: action index → 0...1.
    @Published var similarities: [Int: Double] = [:]
    /// Index that just fired (for UI highlight).
    @Published var lastFiredIndex: Int?
    /// Action ids in most-recently-fired order (front = most recent). Drives
    /// the optional "Sort by activity" ordering in the timeline.
    @Published var activityOrder: [UUID] = []
    /// The action id that just fired, for a brief fade highlight; cleared ~1s later.
    @Published var justFiredID: UUID?
    /// Last fired click point in the same coordinate space as the captured
    /// frame (window-relative for window targets, absolute for full screen,
    /// region-relative for region). Drives the ripple overlay in LivePreviewView.
    /// Cleared ~1.2s after the most recent fire.
    @Published var lastFiredPoint: CGPoint?
    /// Label of the most recently fired action, shown under the live preview
    /// alongside the ripple. Tracks `lastFiredPoint`'s lifetime.
    @Published var lastFiredLabel: String = ""
    @Published var status: String = "Idle"
    /// Time of the last successful auto-save of the open project (D07/U30).
    @Published var lastSavedAt: Date?
    /// Transient "Deleted … — Undo" banner for timeline edits (U04).
    @Published var undoBanner: UndoBanner?

    /// What the single status display (header pill) shows.
    enum StatusKind { case idle, running, matched, error }

    /// A reversible timeline edit: the timeline as it was before the edit.
    struct UndoBanner: Identifiable {
        let id = UUID()
        let message: String
        let previous: Timeline
    }

    /// Derived from `status` + `automationRunning`; the one source for the pill.
    var statusKind: StatusKind {
        if status.hasPrefix("Error") || status.hasPrefix("Choose") || status.hasPrefix("Pick ") || status.hasPrefix("Import failed")
            || status.hasPrefix("Export failed") { return .error }
        if automationRunning && status.hasPrefix("Matched") { return .matched }
        return automationRunning ? .running : .idle
    }

    /// Text for the status pill: the full message for matches, errors and
    /// idle notes ("Stopped", "Add at least one action first"); "Running"
    /// while the loop is simply scanning.
    var statusLabel: String {
        switch statusKind {
        case .running: return "Running"
        default:       return status
        }
    }

    private static let lastProjectKey = "lastOpenedProjectName"
    private var undoToken: UUID?

    // MARK: - Engine

    @Published var automationRunning: Bool = false
    @Published var logEntries: [LogEntry] = []

    private let engine = AutomationEngine()
    private var engineTask: Task<Void, Never>?
    /// Per-fire token used to race-guard `lastFiredPoint`'s clear timer.
    /// Each fire writes a fresh UUID; only the latest timer survives.
    private var lastFiredToken: UUID?

    // MARK: - Logger

    let logger = AppLogger()

    // MARK: - Capture session

    /// The system-picker capture session. Frames only flow while a run or a
    /// Capture Now holds it.
    let picker: PickerCapture
    /// This app state currently holds one `acquire()` of the picker for a run.
    private var holdsPicker = false

    init(picker: PickerCapture = .shared) {
        self.picker = picker
        picker.onFailure = { [weak self] message in
            Task { @MainActor in self?.handlePickerFailure(message) }
        }
        do {
            try AppPersistence.current.handleLaunchArguments()
        } catch {
            fatalError("Could not reset isolated UI-test storage: \(error)")
        }
        loadProjectList()
        // UI-test hook: a project with three actions (Gamma chains after
        // Beta) so list management can be exercised without the editor.
        if AppPersistence.current.isUITest,
           ProcessInfo.processInfo.arguments.contains("-uitest-seed-timeline") {
            let p = Project(name: "Seeded")
            try? p.ensureExists()
            let actions = [
                ClickAction(x: 1, y: 1, label: "Alpha", matchTexts: "a"),
                ClickAction(x: 2, y: 2, label: "Beta", matchTexts: "b"),
                ClickAction(x: 3, y: 3, label: "Gamma", triggerType: .afterTrigger, afterIndex: 2),
            ]
            try? p.saveTimeline(Timeline(name: "Seeded", actions: actions))
            try? p.saveSettings(ProjectSettings())
            loadProjectList()
        }
        // UI-test hook: `-uitest-seed demo` adds a realistic sample project
        // (used for the Help screenshots).
        if DemoSeed.isRequested {
            DemoSeed.install()
            loadProjectList()
            AppPersistence.current.defaults.set(DemoSeed.projectName, forKey: Self.lastProjectKey)
        }
        if projects.isEmpty {
            // Seed a default project so the UI has something to show.
            let p = Project(name: "My First Project")
            try? p.ensureExists()
            try? p.saveTimeline(Timeline(name: "My First Project"))
            try? p.saveSettings(ProjectSettings())
            projects = [p]
        }
        // U29: reopen the project used last time, else the first one.
        let last = AppPersistence.current.defaults.string(forKey: Self.lastProjectKey)
        if let name = projects.first(where: { $0.name == last })?.name ?? projects.first?.name {
            selectProject(name)
        }
        // Mirror logger entries into @Published for SwiftUI.
        // (We keep the AppLogger as the source of truth for file output.)
        logger.startFileLogging(in: logsDirectory())
        if DemoSeed.isRequested { DemoSeed.decorate(self) }
    }

    // MARK: - Project selection / creation

    func loadProjectList() {
        projects = Project.listProjects().map(Project.init(name:))
    }

    func selectProject(_ name: String) {
        // Switching projects while running must stop the engine — otherwise
        // the old project's loop keeps firing clicks while the UI shows the
        // new project.
        if automationRunning { stopAutomation() }
        selectedProjectName = name
        AppPersistence.current.defaults.set(name, forKey: Self.lastProjectKey)
        undoBanner = nil
        lastSavedAt = nil
        let p = Project(name: name)
        settings = p.loadSettings()
        let usable = settings.target.normalizedForThisBuild
        let fellBack = settings.target.enablesIOSActions && !usable.enablesIOSActions
        if fellBack { settings.target = usable }
        timeline = p.loadTimeline() ?? Timeline(name: name)
        similarities.removeAll()
        // MAS only: a project saved with iPhone Mirroring opens on Window instead.
        if fellBack {
            logEntries = [LogEntry("iPhone Mirroring isn't available in this edition. The target was switched to Window; choose a window to continue.", category: .warning)]
        }
        lastFiredIndex = nil
        status = "Idle"
    }

    func newProject() {
        var name = "Untitled"
        var n = 2
        while Project.listProjects().contains(name) {
            name = "Untitled \(n)"; n += 1
        }
        let p = Project(name: name)
        try? p.ensureExists()
        try? p.saveTimeline(Timeline(name: name))
        try? p.saveSettings(ProjectSettings())
        loadProjectList()
        selectProject(name)
        logger.info("Created project \"\(name)\"")
    }

    func deleteProject(_ name: String) {
        let p = Project(name: name)
        try? FileManager.default.removeItem(at: p.directory)
        loadProjectList()
        if selectedProjectName == name {
            selectedProjectName = projects.first?.name
            if let n = selectedProjectName { selectProject(n) }
        }
    }

    /// Prompt user to pick a project folder (timeline.json + screenshots/) OR
    /// a bare timeline JSON file (the Python app also saved standalone
    /// "<name> clicks.json" files) and import it as a new project.
    func importProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        panel.title = "Select a project folder (timeline.json) or a timeline JSON file"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let project: Project
            if url.hasDirectoryPath {
                project = try Project.importFrom(folder: url, as: url.lastPathComponent)
            } else {
                project = try Project.importFrom(timelineFile: url)
            }
            loadProjectList()
            selectProject(project.name)
            logger.info("Imported project \"\(project.name)\"")
        } catch {
            status = "Import failed: \(error.localizedDescription)"
            logger.error("Import failed: \(error.localizedDescription)")
        }
    }

    /// Export the selected project as a self-contained folder the user picks.
    func exportProject() {
        guard let name = selectedProjectName else { return }
        let panel = NSSavePanel()
        panel.title = "Export \(name)"
        panel.prompt = "Export"
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Project(name: name).exportTo(folder: url)
            logger.info("Exported project \"\(name)\" to \(url.path)")
            status = "Exported to \(url.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            status = "Export failed: \(error.localizedDescription)"
            logger.error("Export failed: \(error.localizedDescription)")
        }
    }

    /// Tell the MainWindow to show the Add Action sheet.
    /// MainWindow observes this flag.
    @Published var presentingAddAction = false
    func presentAddAction() {
        presentingAddAction = true
    }

    // MARK: - Timeline mutation (auto-saves)

    func addAction(_ action: ClickAction) {
        timeline.add(action)
        persist()
    }

    func updateAction(at index: Int, with action: ClickAction) {
        timeline.update(at: index, with: action)
        persist()
    }

    /// Rewrites every after-trigger reference through `map` (old 1-based
    /// position -> new 1-based position).
    private func remapAfterIndexes(_ map: (Int) -> Int) {
        for i in timeline.actions.indices where timeline.actions[i].triggerType == .afterTrigger {
            timeline.actions[i].afterIndex = map(timeline.actions[i].afterIndex)
        }
    }

    /// Structural edits invalidate the engine's index-based snapshot, so a
    /// running loop is stopped first (it would keep firing the old list).
    private func prepareStructuralEdit() {
        guard automationRunning else { return }
        stopAutomation()
        status = "Stopped — timeline changed"
    }

    private func showUndo(_ message: String, previous: Timeline) {
        let banner = UndoBanner(message: message, previous: previous)
        undoBanner = banner
        undoToken = banner.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if self?.undoToken == banner.id { self?.undoBanner = nil }
        }
    }

    func undoLastTimelineEdit() {
        guard let banner = undoBanner else { return }
        prepareStructuralEdit()
        timeline = banner.previous
        similarities.removeAll()
        lastFiredIndex = nil
        undoBanner = nil
        persist()
    }

    func removeAction(at index: Int) {
        removeActions(at: [index])
    }

    /// Deletes actions (indices in the current timeline) and repairs
    /// after-trigger chains: a follower of a deleted chained action is
    /// re-parented to that action's own parent; a follower of a deleted
    /// recognition action has no parent left, so it becomes a disabled
    /// recognition action the user can fix.
    func removeActions(at indices: [Int]) {
        let valid = Set(indices.filter { timeline.actions.indices.contains($0) })
        guard !valid.isEmpty else { return }
        let before = timeline
        prepareStructuralEdit()
        var orphaned = 0
        for index in valid.sorted(by: >) {
            let removed = timeline.actions[index]
            let position = index + 1  // 1-based
            for i in timeline.actions.indices where i != index
                && timeline.actions[i].triggerType == .afterTrigger
                && timeline.actions[i].afterIndex == position {
                if removed.triggerType == .afterTrigger {
                    timeline.actions[i].afterIndex = removed.afterIndex
                } else {
                    timeline.actions[i].triggerType = .recognition
                    timeline.actions[i].enabled = false
                    orphaned += 1
                }
            }
            _ = timeline.remove(at: index)
            remapAfterIndexes { $0 > position ? $0 - 1 : $0 }
        }
        similarities.removeAll()
        lastFiredIndex = nil
        persist()
        let what = valid.count == 1 ? "Deleted action" : "Deleted \(valid.count) actions"
        if orphaned > 0 { status = "\(orphaned) chained action(s) lost their trigger and were disabled" }
        showUndo(what, previous: before)
    }

    /// `newOrder[newPosition] = oldIndex`; applies the permutation and
    /// remaps after-trigger references so chains still point at the same
    /// actions.
    func reorderActions(newOrder: [Int]) {
        guard newOrder.count == timeline.actions.count,
              Set(newOrder) == Set(timeline.actions.indices),
              newOrder != Array(timeline.actions.indices) else { return }
        let before = timeline
        prepareStructuralEdit()
        var newPositionOfOld = [Int](repeating: 0, count: newOrder.count)
        for (newPos, old) in newOrder.enumerated() { newPositionOfOld[old] = newPos }
        let reordered = newOrder.map { timeline.actions[$0] }
        timeline.actions = reordered
        remapAfterIndexes { old in
            newPositionOfOld.indices.contains(old - 1) ? newPositionOfOld[old - 1] + 1 : old
        }
        similarities.removeAll()
        lastFiredIndex = nil
        persist()
        showUndo("Moved action", previous: before)
    }

    /// List.onMove entry point (source offsets / destination in the old order).
    func moveActions(fromOffsets source: IndexSet, toOffset destination: Int) {
        var order = Array(timeline.actions.indices)
        order.move(fromOffsets: source, toOffset: destination)
        reorderActions(newOrder: order)
    }

    /// U16: copy an action directly below the original.
    func duplicateAction(at index: Int) {
        guard timeline.actions.indices.contains(index) else { return }
        let before = timeline
        prepareStructuralEdit()
        var copy = timeline.actions[index]
        copy.id = UUID()
        copy.label = copy.label.isEmpty ? "" : "\(copy.label) copy"
        let insertPosition = index + 2  // 1-based position the copy takes
        remapAfterIndexes { $0 >= insertPosition ? $0 + 1 : $0 }
        if copy.triggerType == .afterTrigger, copy.afterIndex >= insertPosition { copy.afterIndex += 1 }
        timeline.actions.insert(copy, at: index + 1)
        similarities.removeAll()
        lastFiredIndex = nil
        persist()
        showUndo("Duplicated action", previous: before)
    }

    // MARK: - Project rename (D04/U16)

    /// Validates a project name; returns a user-facing problem or nil.
    func renameProblem(for newName: String, from oldName: String) -> String? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "Enter a name." }
        if name.count > 80 { return "Use 80 characters or fewer." }
        if name.contains("/") || name.contains(":") || name.hasPrefix(".") {
            return "Names can't contain / or : or start with a dot."
        }
        if name != oldName,
           projects.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.name != oldName }) {
            return "A project with this name already exists."
        }
        return nil
    }

    /// Renames the project folder on disk and the timeline's own name.
    @discardableResult
    func renameProject(_ oldName: String, to newName: String) -> String? {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = renameProblem(for: name, from: oldName) { return problem }
        if name == oldName { return nil }
        if automationRunning && selectedProjectName == oldName { stopAutomation() }
        let from = Project(name: oldName).directory
        let to = Project(name: name).directory
        do {
            if oldName.caseInsensitiveCompare(name) == .orderedSame {
                // Case-only change on a case-insensitive volume: hop via a temp name.
                let hop = from.deletingLastPathComponent().appendingPathComponent(".rename-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: from, to: hop)
                try FileManager.default.moveItem(at: hop, to: to)
            } else {
                try FileManager.default.moveItem(at: from, to: to)
            }
        } catch {
            logger.error("Rename failed: \(error.localizedDescription)")
            return "Couldn't rename: \(error.localizedDescription)"
        }
        let renamed = Project(name: name)
        if var t = renamed.loadTimeline() {
            t.name = name
            try? renamed.saveTimeline(t)
        }
        loadProjectList()
        if selectedProjectName == oldName { selectProject(name) }
        logger.info("Renamed project \"\(oldName)\" to \"\(name)\"")
        return nil
    }

    func clearLog() {
        logger.clear()
        logEntries = []
    }

    func moveAction(from source: Int, to dest: Int) {
        moveActions(fromOffsets: IndexSet(integer: source), toOffset: dest)
    }

    func setSettings(_ newSettings: ProjectSettings) {
        settings = newSettings
        persistSettings()
    }

    private func persist() {
        guard let name = selectedProjectName else { return }
        let p = Project(name: name)
        if (try? p.saveTimeline(timeline)) != nil { lastSavedAt = Date() }
    }

    private func persistSettings() {
        guard let name = selectedProjectName else { return }
        let p = Project(name: name)
        if (try? p.saveSettings(settings)) != nil { lastSavedAt = Date() }
    }

    private func logsDirectory() -> URL {
        let dir = AppPersistence.current.logsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Automation lifecycle

    func startAutomation() {
        guard let name = selectedProjectName else { return }
        guard !timeline.actions.isEmpty else {
            status = "Add at least one action first"
            return
        }
        if settings.target.isUnconfigured {
            status = "Choose a window to capture first"  // U25: no silent auto-pick
            return
        }
        let project = Project(name: name)
        automationRunning = true
        status = "Starting…"

        // Subscribe to engine events on the main actor.
        engineTask?.cancel()
        let stream = engine.events
        engineTask = Task { [weak self] in
            guard let self else { return }
            for await event in stream {
                await self.handle(event)
            }
        }
        // Make sure the system picker has handed over what the target needs
        // (it shows the picker first when this launch has no selection), start
        // the frames, then spawn the engine loop.
        Task { @MainActor in
            if picker.needsPicking(for: settings.target) {
                status = "Waiting for your choice in the macOS picker…"
                let chosen = await choosePickerContent()
                if chosen == nil || picker.needsPicking(for: settings.target) {
                    stopAutomation()
                    status = "Pick the window again"
                    logger.warning(chosen == nil
                        ? "Nothing was chosen in the macOS picker, so the run did not start."
                        : "That choice does not match the target (for a region, choose the display it is on), so the run did not start.")
                    return
                }
            }
            guard automationRunning else { return }   // stopped while the picker was open
            guard await picker.acquire() else {
                stopAutomation()
                status = "Pick the window again"
                logger.warning("No picture arrived from the chosen window. Choose it again.")
                return
            }
            holdsPicker = true
            guard automationRunning else { releasePicker(); return }
            let inputs = EngineInputs(
                project: project,
                settings: settings,
                timeline: timeline,
                referenceImages: loadReferenceImages(for: project)
            )
            await engine.start(inputs)
        }
    }

    func stopAutomation() {
        Task { await engine.stop() }
        automationRunning = false
        engineTask?.cancel()
        engineTask = nil
        releasePicker()
    }

    /// Give the picker's stream back (the menu-bar sharing indicator goes away).
    private func releasePicker() {
        guard holdsPicker else { return }
        holdsPicker = false
        picker.release()
    }

    // MARK: - System picker

    /// Show the macOS picker for what the current target needs and adopt the
    /// choice into the saved target (window id, display). Returns the choice,
    /// nil when the user cancelled.
    @MainActor
    func choosePickerContent() async -> PickedContent? {
        let target = settings.target
        guard let picked = await picker.choose(PickerCapture.mode(for: target)) else {
            logger.info("No window chosen",
                        details: "The picker was cancelled, failed to open, or got no answer. If macOS shows that this app is already sharing, click Stop Sharing in its panel, then choose again.")
            status = "No window chosen"
            return nil
        }
        var s = settings
        switch target {
        case .window:
            if picked.kind == .window { s.target = .window(owner: picked.ownerName, windowID: picked.windowID) }
        case .fullScreen:
            if picked.kind == .display { s.target = .fullScreen(picked.displayID) }
        case .iphoneMirroring, .region:
            break
        }
        if s.target != settings.target { setSettings(s) }
        let rect = picked.kind == .window ? PickerCapture.liveWindow(id: picked.windowID)?.frame : nil
        logger.info("Chosen in the macOS picker: \(picked.summary)",
                    details: (rect.map { "window bounds read from the window server: \(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height)); " } ?? "") + "CGPreflightScreenCaptureAccess=\(CGPreflightScreenCaptureAccess())")
        return picked
    }

    /// The capture stream failed or its target went away: say so, stop the run.
    func handlePickerFailure(_ message: String) {
        logger.warning(message)
        if automationRunning { stopAutomation() }
        status = "Pick the window again"
    }

    /// Handle an engine event on the main actor — mutate @Published state.
    private func handle(_ event: EngineEvent) async {
        switch event {
        case .matchUpdate(let scores, let best):
            similarities.removeAll(keepingCapacity: true)
            for s in scores { similarities[s.index] = s.similarity }
            if let best {
                status = "Matched action #\(best + 1) (\(Int((similarities[best] ?? 0) * 100))%)"
            }
        case .status(let s):
            status = s
        case .actionFired(let index, let reason):
            lastFiredIndex = index
            if timeline.actions.indices.contains(index) {
                let action = timeline.actions[index]
                let id = action.id
                activityOrder.removeAll { $0 == id }
                activityOrder.insert(id, at: 0)
                justFiredID = id
                // Publish the fired click point for the live-preview ripple.
                // action.x/y are already in the same coordinate space as the
                // captured frame (window-relative, absolute, or region-relative).
                lastFiredPoint = CGPoint(x: action.x, y: action.y)
                lastFiredLabel = action.label.isEmpty ? "Action #\(index + 1)" : action.label
                let token = UUID()
                lastFiredToken = token
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if self?.justFiredID == id { self?.justFiredID = nil }
                }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    // Only clear if no newer fire has replaced us.
                    if self?.lastFiredToken == token {
                        self?.lastFiredPoint = nil
                    }
                }
            }
            // The activity log's single line per executed click (the engine
            // reports it through .actionFired only after the click went out).
            let firedName = timeline.actions.indices.contains(index) && !timeline.actions[index].label.isEmpty
                ? timeline.actions[index].label : "Action #\(index + 1)"
            logger.click("Fired: \(firedName)", details: reason)
        case .finished(let reason):
            automationRunning = false
            releasePicker()
            switch reason {
            case .userStopped:  status = "Stopped"
            case .completed:
                // The engine sends its run summary as a .status just before;
                // keep it, falling back to "Completed" for a bare scan line.
                if status.hasPrefix("Matched") || status.hasPrefix("Starting") || status == "Idle" {
                    status = "Completed"
                }
            case .error(let e): status = "Error: \(e)"
            }
        case .log(let entry):
            logger.log(entry.message, category: entry.category, details: entry.details)
        }
        // Mirror logger → @Published for SwiftUI.
        logEntries = logger.entries
    }

    /// Load every per-action reference screenshot into a [index: CGImage].
    private func loadReferenceImages(for project: Project) -> [Int: CGImage] {
        var out: [Int: CGImage] = [:]
        for (i, action) in timeline.actions.enumerated() {
            guard !action.screenshotPath.isEmpty,
                  let ns = project.loadActionScreenshot(pathOrName: action.screenshotPath),
                  let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            out[i] = cg
        }
        return out
    }
}
