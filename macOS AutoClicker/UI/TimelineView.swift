//
//  TimelineView.swift
//  macOS AutoClicker
//
//  The action list. Each row shows a thumbnail, label, live similarity
//  bar, enabled toggle, and edit/delete affordances. Replaces the PyQt6
//  timeline table.
//

import SwiftUI
import AppKit

struct TimelineView: View {
    @ObservedObject var appState: AppState
    @State private var editTarget: EditTarget?
    @State private var sortByActivity = false
    /// Selected action ids (multi-select); drives the Delete key (D03/U04).
    @State private var selection: Set<UUID> = []

    /// Actions in display order. When "Sort by activity" is on, the most
    /// recently matched actions float to the top (by AppState.activityOrder);
    /// everything else keeps its natural order. `offset` is the real timeline
    /// index (used for editing/deleting/scores).
    private var displayedActions: [(offset: Int, element: ClickAction)] {
        let base = appState.timeline.actions.enumerated().map { (offset: $0.offset, element: $0.element) }
        guard sortByActivity else { return base }
        let rank = Dictionary(uniqueKeysWithValues:
            appState.activityOrder.enumerated().map { ($0.element, $0.offset) })
        return base.sorted { a, b in
            let ra = rank[a.element.id] ?? Int.max
            let rb = rank[b.element.id] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }
    }

    /// Identifiable wrapper so the editor is presented via `.sheet(item:)` —
    /// that rebuilds the sheet (and re-seeds its @State) for the exact action
    /// each time. `.sheet(isPresented:)` captured a stale/nil seed, so the
    /// editor opened blank when editing an existing action.
    private struct EditTarget: Identifiable { let id: Int }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Toggle(isOn: $sortByActivity.animation(.easeInOut(duration: 0.35))) {
                    Label("Sort by activity", systemImage: "bolt.fill")
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Move the action that fired most recently to the top of the list")
                .accessibilityIdentifier("sortByActivitySwitch")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            Divider()

            if appState.timeline.actions.isEmpty {
                emptyState
            } else {
                list
            }

            if let banner = appState.undoBanner {
                undoBar(banner)
            }
        }
        .sheet(item: $editTarget) { target in
            ActionEditorSheet(
                appState: appState,
                isPresented: Binding(
                    get: { editTarget != nil },
                    set: { if !$0 { editTarget = nil } }
                ),
                editIndex: target.id,
                seed: appState.timeline.actions.indices.contains(target.id)
                    ? appState.timeline.actions[target.id] : nil
            )
        }
    }

    /// D05/D06/U18: one explicit call to action, no list chrome behind it.
    private var emptyState: some View {
        MainEmptyState(
            icon: "cursorarrow.motionlines",
            title: "No actions yet",
            message: "An action clicks when the screen matches its reference screenshot or text.",
            actionTitle: "Add your first action",
            actionIdentifier: "addFirstActionButton",
            actionHelp: "Open the action editor to add the first click to this project"
        ) {
            appState.presentAddAction()
        }
    }

    private func undoBar(_ banner: AppState.UndoBanner) -> some View {
        HStack(spacing: DesignTokens.Spacing.s) {
            Text(banner.message)
                .font(.caption)
            Spacer()
            Button("Undo") { appState.undoLastTimelineEdit() }
                .buttonStyle(.link)
                .accessibilityIdentifier("undoTimelineEditButton")
                .help("Restore the timeline as it was before this change")
        }
        .padding(.horizontal, DesignTokens.Spacing.m)
        .padding(.vertical, DesignTokens.Spacing.s)
        .background(.bar)
    }

    private func deleteSelected() {
        let indices = appState.timeline.actions.enumerated()
            .filter { selection.contains($0.element.id) }.map(\.offset)
        selection.removeAll()
        appState.removeActions(at: indices)
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(displayedActions, id: \.element.id) { item in
                actionRow(idx: item.offset, action: item.element)
            }
            // Reordering is only meaningful in timeline order.
            .onMove(perform: sortByActivity ? nil : { source, destination in
                appState.moveActions(fromOffsets: source, toOffset: destination)
            })
            .onDelete { offsets in
                appState.removeActions(at: offsets.map { displayedActions[$0].offset })
            }
        }
        .onDeleteCommand { deleteSelected() }
        .animation(.easeInOut(duration: 0.35), value: appState.activityOrder)
        .listStyle(.inset)
        .accessibilityIdentifier("timelineList")
    }

    @ViewBuilder
    private func actionRow(idx: Int, action: ClickAction) -> some View {
        HStack(spacing: DesignTokens.Spacing.m) {
            // Number badge / highlight
            ZStack {
                Circle()
                    .fill(appState.lastFiredIndex == idx ? Color.accentColor.opacity(0.25) : Color.clear)
                Text("\(idx + 1)")
                    .font(.caption.monospaced())
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .help("This action’s number in the list. “After another action” uses these numbers.")
            }
            .frame(width: DesignTokens.Spacing.xl + DesignTokens.Spacing.xs,
                   height: DesignTokens.Spacing.xl + DesignTokens.Spacing.xs)

            thumbnail(for: action)
                .help("A small picture of this action’s screenshot. “OCR” means it looks for text instead. A question mark means no screenshot or text is set yet.")

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.s) {
                    Text(rowTitle(idx: idx, action: action))
                        .font(.body.weight(.medium))
                        .strikethrough(!action.enabled)
                        .lineLimit(1)
                        .help(action.enabled ? "This action’s name" : "This action is turned off, so it is skipped while running")

                    metaLabel(action: action)
                        .font(.caption)
                        .foregroundStyle(DesignTokens.Text.secondary)
                        .lineLimit(1)
                        .layoutPriority(-1)
                        .help("Quick summary: what it does, how many times it repeats, and its delay")
                }

                similarityBar(for: idx, action: action)
                    .help("How closely the screen matches this action right now. The number turns green when it is close enough for the action to fire.")
            }
            // Take all free width so a long title is shown whole; the meta label yields first.
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                editTarget = EditTarget(id: idx)
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.borderless)
            .help("Edit this action")
            .accessibilityLabel("Edit \(rowTitle(idx: idx, action: action))")
            .accessibilityIdentifier("editActionButton")

            Toggle("Enabled", isOn: enabledBinding(at: idx))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .help("Turn this action on or off without deleting it. A turned-off action stays in the list but is skipped.")
        }
        .padding(.vertical, DesignTokens.Spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityValue("\(Int((appState.similarities[idx] ?? 0) * 100)) percent match")
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.small)
                .fill(Color.accentColor.opacity(appState.justFiredID == action.id ? 0.28 : 0))
                .animation(.easeInOut(duration: 0.5), value: appState.justFiredID)
        )
        .contentShape(Rectangle())
        // simultaneous, so the double-tap never swallows the list's own
        // single-click selection (needed for the Delete key).
        .simultaneousGesture(TapGesture(count: 2).onEnded { editTarget = EditTarget(id: idx) })
        .tag(action.id)
        .contextMenu {
            Button { editTarget = EditTarget(id: idx) } label: { Label("Edit…", systemImage: "square.and.pencil") }
                .help("Open this action to change it")
            Button { appState.duplicateAction(at: idx) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                .help("Make a copy of this action just below it")
            Button {
                var a = action
                a.enabled.toggle()
                appState.updateAction(at: idx, with: a)
            } label: {
                Label(action.enabled ? "Disable" : "Enable", systemImage: action.enabled ? "pause.circle" : "play.circle")
            }
            .help(action.enabled ? "Turn this action off without deleting it" : "Turn this action back on")
            Divider()
            // Keyboard / VoiceOver alternative to drag-reordering (D03/U17).
            Button { appState.moveActions(fromOffsets: IndexSet(integer: idx), toOffset: idx - 1) } label: {
                Label("Move Up", systemImage: "arrow.up")
            }
            .help("Move this action one place up the list")
            .disabled(idx == 0)
            Button { appState.moveActions(fromOffsets: IndexSet(integer: idx), toOffset: idx + 2) } label: {
                Label("Move Down", systemImage: "arrow.down")
            }
            .help("Move this action one place down the list")
            .disabled(idx >= appState.timeline.actions.count - 1)
            Divider()
            Button(role: .destructive) {
                selection.remove(action.id)
                appState.removeAction(at: idx)
            } label: { Label("Delete Action", systemImage: "trash") }
                .help("Delete this action (Undo appears below the list)")
        }
        .help("Double-click to edit, right-click for more, press Delete to remove")
    }

    private func rowTitle(idx: Int, action: ClickAction) -> String {
        action.label.isEmpty ? "Action \(idx + 1)" : action.label
    }

    @ViewBuilder
    private func thumbnail(for action: ClickAction) -> some View {
        if !action.screenshotPath.isEmpty,
           let name = appState.selectedProjectName,
           let img = Project(name: name).loadActionScreenshot(pathOrName: action.screenshotPath) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: DesignTokens.Size.thumbnail, height: DesignTokens.Size.thumbnail)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.small))
        } else if !action.ocrPatterns.isEmpty {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.small)
                .fill(Color.accentColor.opacity(0.15))
                .frame(width: DesignTokens.Size.thumbnail, height: DesignTokens.Size.thumbnail)
                .overlay(
                    VStack(spacing: 0) {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 16))
                        Text("OCR").font(.system(size: 8, weight: .semibold))
                    }
                    .foregroundStyle(.tint)
                )
        } else {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.small)
                .fill(Color.secondary.opacity(0.12))
                .frame(width: DesignTokens.Size.thumbnail, height: DesignTokens.Size.thumbnail)
                .overlay(Image(systemName: "questionmark").foregroundStyle(.secondary))
        }
    }

    @ViewBuilder
    private func similarityBar(for idx: Int, action: ClickAction) -> some View {
        let sim = appState.similarities[idx] ?? 0
        let isMatch = sim >= action.threshold
        HStack(spacing: DesignTokens.Spacing.s) {
            // Fixed-width column so bars align across rows (D16).
            ProgressView(value: sim, total: 1.0)
                .progressViewStyle(.linear)
                .tint(isMatch ? DesignTokens.Status.go : .accentColor)
                .frame(width: DesignTokens.Size.similarityBar)
                .help("Fills up as the screen gets closer to this action’s screenshot")
                .accessibilityHidden(true)
            Text("\(Int(sim * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(isMatch ? DesignTokens.Status.go : DesignTokens.Text.secondary)
                .frame(width: DesignTokens.Spacing.xl + DesignTokens.Spacing.m, alignment: .trailing)
                .help("How closely the screen matches right now, as a percentage. It turns green when it is close enough for the action to fire.")
        }
    }

    /// U22/D16: human wording instead of raw enum values.
    private func clickTypeName(_ t: ClickType) -> String {
        switch t {
        case .single:      return "Click"
        case .double:      return "Double click"
        case .longPress:   return "Long press"
        case .rightClick:  return "Right click"
        case .middleClick: return "Middle click"
        case .tripleClick: return "Triple click"
        case .scrollUp:    return "Scroll up"
        case .scrollDown:  return "Scroll down"
        case .drag:        return "Drag"
        }
    }

    private func metaLabel(action: ClickAction) -> some View {
        var bits: [String] = []
        switch action.actionType {
        case .click:    bits.append(clickTypeName(action.clickType))
        case .openApp:  bits.append("Open app")
        case .closeApp: bits.append("Close app")
        }
        if action.repeatCount > 1 { bits.append("×\(action.repeatCount)") }
        if action.delayMs > 0 { bits.append("+\(action.delayMs) ms") }
        return Text(bits.joined(separator: " · "))
    }

    /// Resolved by action id, not position: when the timeline shrinks (project
    /// switch, delete) SwiftUI can still evaluate a stale row's binding, and an
    /// index lookup then crashed with index out of range.
    private func enabledBinding(at idx: Int) -> Binding<Bool> {
        let id = appState.timeline.actions.indices.contains(idx) ? appState.timeline.actions[idx].id : nil
        return Binding(
            get: { appState.timeline.actions.first { $0.id == id }?.enabled ?? false },
            set: { newValue in
                guard let i = appState.timeline.actions.firstIndex(where: { $0.id == id }) else { return }
                var a = appState.timeline.actions[i]
                a.enabled = newValue
                appState.updateAction(at: i, with: a)
            }
        )
    }
}
