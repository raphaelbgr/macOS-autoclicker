//
//  HelpWindow.swift
//  macOS AutoClicker
//
//  The in-app Help window: a sidebar of guides and a readable detail pane with
//  numbered steps and screenshots (asset-catalog image sets named
//  `help-<topic>-<n>`, each with a light and a dark variant). Also the small
//  "?" button that opens the window at a given guide.
//
//  Like MainWindow, this uses HSplitView rather than NavigationSplitView.
//

import SwiftUI
import AppKit

// MARK: - Guides

enum HelpGuide: String, CaseIterable, Identifiable {
    case gettingStarted, chooseTarget, addAction, whenActionsFire, runAndStop, projects, troubleshooting, shortcuts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gettingStarted:  return "Getting started"
        case .chooseTarget:    return "Choose what to watch"
        case .addAction:       return "Add an action"
        case .whenActionsFire: return "When actions fire"
        case .runAndStop:      return "Run and stop"
        case .projects:        return "Projects"
        case .troubleshooting: return "Troubleshooting"
        case .shortcuts:       return "Keyboard shortcuts"
        }
    }

    var symbol: String {
        switch self {
        case .gettingStarted:  return "sparkles"
        case .chooseTarget:    return "scope"
        case .addAction:       return "plus.circle"
        case .whenActionsFire: return "clock"
        case .runAndStop:      return "play.circle"
        case .projects:        return "folder"
        case .troubleshooting: return "wrench.and.screwdriver"
        case .shortcuts:       return "keyboard"
        }
    }
}

struct HelpStep: Identifiable {
    let id: Int
    var heading: String?
    var text: String
    /// Asset-catalog name of a screenshot (`help-<topic>-<n>`), if the step has one.
    var image: String?
    var caption: String?

    init(_ id: Int, heading: String? = nil, _ text: String, image: String? = nil, caption: String? = nil) {
        self.id = id; self.heading = heading; self.text = text; self.image = image; self.caption = caption
    }
}

struct HelpContent {
    var intro: String
    var steps: [HelpStep]
    /// Numbered steps (a procedure) or plain headed paragraphs (reference).
    var numbered = true
    /// Key + meaning rows, for the shortcuts guide.
    var shortcuts: [(keys: String, meaning: String)] = []
}

/// Every image name the guides use, so tests can check each one exists.
@MainActor
enum HelpContentCatalog {
    static var allImageNames: [String] {
        HelpGuide.allCases.flatMap { content(for: $0).steps.compactMap(\.image) }
    }

    /// Whether the iPhone Mirroring app commands exist in this edition. The Mac
    /// App Store edition is sandboxed and cannot drive them.
    static var hasPhoneAppCommands: Bool { ActionType.openApp.isAvailableInThisBuild }

    static func content(for guide: HelpGuide) -> HelpContent {
        switch guide {
        case .gettingStarted:  return gettingStarted
        case .chooseTarget:    return chooseTarget
        case .addAction:       return addAction
        case .whenActionsFire: return whenActionsFire
        case .runAndStop:      return runAndStop
        case .projects:        return projects
        case .troubleshooting: return troubleshooting
        case .shortcuts:       return shortcuts
        }
    }

    private static var inputPermissionName: String {
        #if MAS
        return "Mouse Control"
        #else
        return "Accessibility"
        #endif
    }

    private static var gettingStarted: HelpContent {
        HelpContent(
            intro: "OCR AutoClicker watches part of your screen and clicks for you. You show it what to look for, either a screenshot of a button or some words (OCR means the app can read text on the screen), and tell it where to click. When the screen matches, it clicks. Everything stays on this Mac: the app never connects to the internet, and your screenshots, text reading and clicks are never sent anywhere.",
            steps: [
                HelpStep(1, heading: "Allow \(inputPermissionName)",
                         "This lets the app move the pointer and click for you. It only clicks where your actions tell it to. When you first open the app, a setup card shows it. Press its button to open the right page in System Settings, then turn on the switch for OCR AutoClicker, under Privacy & Security, Accessibility. This is the only permission the app asks for: it needs no Screen Recording.",
                         image: "help-permissions-1", caption: "The setup card shows the permission and whether it is on."),
                HelpStep(2, heading: "Check it again any time",
                         "Open Settings (⌘,) to see Granted or Not granted, updated every couple of seconds. If you chose Skip for now, a yellow bar at the top of the window reminds you, with a Fix button that brings the setup card back."),
                HelpStep(3, heading: "Choose what to watch with the macOS picker",
                         "Press Choose Window… (or Choose Display…) and macOS shows its own picker. Click the window to watch. The app only sees what you pick there. macOS forgets the choice when the app quits, so choose again after every start: a saved window shows its name with the button to pick it again. While the app is capturing, macOS shows a screen-sharing indicator in the menu bar. It goes away when the app is idle."),
                HelpStep(4, heading: "If a window closes",
                         "When the window being watched closes, or its app quits, the app stops with “Pick the window again” and a line in the activity log. Choose the window again, then press Start."),
                HelpStep(5, heading: "Look around",
                         "On the left are your projects. At the top are the target buttons and the Start button. The list in the middle holds your actions, and the right side shows the live preview and the activity log.",
                         image: "help-overview-1", caption: "The main window with a sample project."),
                HelpStep(6, heading: "Next",
                         "Choose what to watch, then add your first action. The next two guides show how."),
            ])
    }

    #if MAS
    private static let targetCaption = "Window, Region and Full Screen."
    #else
    private static let targetCaption = "Window, Region, Full Screen and iPhone Mirroring."
    #endif

    private static var chooseTarget: HelpContent {
        var steps: [HelpStep] = [
            HelpStep(1, heading: "Find the target buttons",
                     "Under the project name there is a row of buttons. They decide which part of your screen the app watches and clicks in. Each project remembers its own choice.",
                     image: "help-target-1", caption: Self.targetCaption),
            HelpStep(2, heading: "Window",
                     "Choose Window at the top, then press Choose Window… and click the app window in the macOS picker. The app follows that window, and its clicks stay inside it. The picker lists the windows that are open. macOS asks again each time the app starts: the saved name stays, and the button picks it again."),
            HelpStep(3, heading: "Region",
                     "Choose Region and press Draw Region. Drag a rectangle over the part of the screen to watch, then let go. Press Esc to cancel. The rectangle’s corner and size are shown next to the button. Then press Choose Display… and click the display that holds the rectangle in the macOS picker. Use Region when you want to watch something that is not a single window."),
            HelpStep(4, heading: "Full Screen",
                     "Choose Full Screen, then press Choose Display… and click the display to watch in the macOS picker. The app can look at and click anywhere on that display."),
        ]
        var goodToKnow = 5
        #if !MAS
        var phone = "Choose iPhone Mirroring, then press Choose Window… and click the iPhone Mirroring window in the macOS picker. Open that app first, with your phone’s screen showing."
        if hasPhoneAppCommands {
            phone += " This choice also adds the Open app and Close app actions."
        }
        steps.append(HelpStep(5, heading: "iPhone Mirroring", phone))
        goodToKnow = 6
        #endif
        steps.append(HelpStep(goodToKnow, heading: "Good to know",
                              "Click positions are measured from the top-left corner of the target. The app never clicks blind: if another window covers the spot, or the target is hidden or minimized, the click is skipped and a note appears in the activity log."))
        return HelpContent(intro: "The target is the part of your screen the app looks at. Pick it before you press Start.", steps: steps)
    }

    private static var addAction: HelpContent {
        var gestures = "Click, Double click, Triple click, Right click, Middle click, Long press (it holds the button down; set the Hold duration), Drag (it presses at Position and lets go at End position), Scroll up and Scroll down (five lines each time)."
        if hasPhoneAppCommands {
            gestures += " When the target is iPhone Mirroring you can also choose Open app or Close app."
        }
        return HelpContent(
            intro: "An action is one thing the app does. Most actions mean: when the screen looks like this, click there. Press Add Action at the top right (or ⌘↩) to make one.",
            steps: [
                HelpStep(1, heading: "Open the editor",
                         "Press Add Action. The editor opens as a sheet over the window. The ? button at its top right brings you back to this guide.",
                         image: "help-editor-1", caption: "The top of the action editor: name, gesture and trigger."),
                HelpStep(2, heading: "Name it (optional)",
                         "A name such as “Click Refresh” makes the list easier to read. If you leave it empty, the action is called Action 1, Action 2 and so on."),
                HelpStep(3, heading: "Choose the gesture", gestures),
                HelpStep(4, heading: "Take a screenshot to look for",
                         "Make sure the button or message you care about is on screen. Then press Capture Now, or the dashed box. The app takes a picture of the target as it looks right now. If you have not chosen the window since the app started, the macOS picker opens first."),
                HelpStep(5, heading: "Watch only part of it (optional)",
                         "Drag a box on the screenshot to watch just that part, for example one button. The rest of the window can then change without upsetting the match. Clear area goes back to the whole picture."),
                HelpStep(6, heading: "Or look for words",
                         "Under “Also fire when this text appears”, type words separated by commas. The app reads the text on screen and fires when it sees any of them. You can also click one of the words the app found in your screenshot, or type your own and press Add."),
                HelpStep(7, heading: "Set how exact the match must be",
                         "The slider runs from Loose to Strict. It starts at 85%. If the action fires when it should not, move it right. If it never fires, move it left."),
                HelpStep(8, heading: "Choose where to click",
                         "Click the screenshot where the click should land. A cross-hair marks the spot. You can also type X and Y, which count pixels from the top-left corner of the target. The Add button stays grey, with the reason shown below, until a spot is chosen."),
                HelpStep(9, heading: "Repeat count",
                         "Under Click, Repeat count sets how many times the gesture is sent each time the action fires. There is a very short pause between repeats."),
                HelpStep(10, heading: "Try it first",
                         "Test match now looks at the target once and shows how closely it matches your screenshot and words, and whether the action would fire. It never clicks."),
                HelpStep(11, heading: "Save",
                         "Press Add (or Save when you are editing). Cancel, or Esc, closes the editor without saving."),
            ])
    }

    private static var whenActionsFire: HelpContent {
        HelpContent(
            intro: "Every action has a trigger that decides when it fires. Choose it with Type under Trigger in the action editor.",
            steps: [
                HelpStep(1, heading: "When screen matches",
                         "The usual choice. The action fires when the screen looks like your screenshot, or shows one of your words. Delay before action waits that long after the match before it acts, which helps when a button needs a moment before it can be clicked."),
                HelpStep(2, heading: "Custom wait after firing",
                         "After a screen-match action fires, it waits before it can fire again. By default this is the project’s wait (1000 ms, which is one second, unless you changed it in Project Options). Turn on Custom wait after firing to give this one action its own wait."),
                HelpStep(3, heading: "After another action",
                         "Pick the action to follow under After action. When that action fires, this one fires too, after its own delay. This is how you make a short sequence: for example, click Continue, then click Done 800 ms later. The project needs at least one other action first.",
                         image: "help-trigger-2", caption: "An action that follows another one."),
                HelpStep(4, heading: "Repeatedly, every…",
                         "The action fires on a timer, with no screenshot or text needed. Type the time in milliseconds: 1000 ms is one second, and the smallest allowed is 50 ms. You can still capture a screenshot to aim the click on it.",
                         image: "help-trigger-1", caption: "A timer action that fires every 2000 ms."),
                HelpStep(5, heading: "Turn actions on and off",
                         "The switch at the right of each action in the list turns it off without deleting it. A turned-off action is skipped when you run."),
            ])
    }

    private static var runAndStop: HelpContent {
        HelpContent(
            intro: "Running means the app keeps looking at your target and fires your actions whenever they are due.",
            steps: [
                HelpStep(1, heading: "Start",
                         "Check that a target is chosen and the project has actions. Then press Start at the top right, or ⌘R. The status at the top right changes to Running.",
                         image: "help-run-1", caption: "Match bars, the live preview and the activity log."),
                HelpStep(2, heading: "Watch it work",
                         "Each action in the list has a bar showing how closely the screen matches it right now. The number turns green when it is close enough to fire. The live preview shows the latest picture of your target about once a second, with a red ripple where a click landed. The activity log lists every match, click, skipped click and problem."),
                HelpStep(3, heading: "Stop",
                         "Press Stop, or ⌘., or use the global shortcut from any app. Yours is \(HotkeyDisplay.current) (the default is ⌃⌥⌘S). You can change it in Settings, under Hotkey. This shortcut is also your emergency stop while another app is in front."),
                HelpStep(4, heading: "Stop on its own",
                         "Press the Project Options button (the sliders icon) near the top right. Turn on Stop after clicks to stop after that many actions have fired (a chain of follow-up actions counts as one). Turn on Stop after time to stop after that many seconds. When a limit is reached the log shows a line beginning “Completed”."),
                HelpStep(5, heading: "Other project options",
                         "Match method: Overall look forgives small changes; Exact pixels needs an almost identical picture. Capture interval: how often the app looks at the screen. Default exactness: how strict new actions start. Wait after each click: the pause before a screen-match action can fire again. Restore cursor after each click: the pointer jumps to the spot, clicks, and returns."),
                HelpStep(6, heading: "Activity log",
                         "Clear removes the lines you see. The saved log files stay on your Mac, and Open Logs shows them in Finder."),
            ])
    }

    private static var projects: HelpContent {
        HelpContent(
            intro: "A project is a saved set of actions, with its own target and options. Your projects are listed on the left.",
            steps: [
                HelpStep(1, heading: "New project",
                         "Press the + at the top of the list, or choose File, New Project (⌘N). A new, empty project opens.",
                         image: "help-projects-1", caption: "The project list, with a sample project selected."),
                HelpStep(2, heading: "Rename",
                         "Double-click a project, or right-click it and choose Rename…. Type the new name and press Return."),
                HelpStep(3, heading: "Import",
                         "Press the import button at the top of the list, or choose File, Import Project…. Pick a project folder that contains timeline.json, or a single timeline .json file."),
                HelpStep(4, heading: "Export",
                         "Right-click a project and choose Export Project…, or use File, Export Project…. Pick where to save it. You get a self-contained folder with the actions and screenshots, which makes a good backup."),
                HelpStep(5, heading: "Delete",
                         "Right-click a project and choose Delete Project…, then confirm. This removes the project, its actions and its screenshots from this Mac for good, so export it first if you may want it back."),
                HelpStep(6, heading: "Saving",
                         "There is no Save button. Your project is saved after every change, and the time of the last save is shown under the project name."),
            ])
    }

    private static var troubleshooting: HelpContent {
        var steps: [HelpStep] = [
                HelpStep(1, heading: "It never finds a match",
                         "Open the action and press Test match now. It shows the match percentage and what the action needs. The activity log also shows lines like “No match — best 52% (needs 85%)”. If the match is close, move the strictness slider left. If the picture keeps changing, drag a box so only the stable part is watched, or look for words instead. You can also switch Project Options to Overall look, which forgives small changes. Capture the screenshot again if the app looks different now, for example after a theme change."),
                HelpStep(2, heading: "The click lands in the wrong place",
                         "Click positions are measured from the top-left corner of the target. If you moved or resized the target window, or changed what is being watched, capture the screenshot again with the window the way you will use it, then click the spot on the new picture."),
                HelpStep(3, heading: "The permission looks off after I turned it on",
                         "A new permission can need the app to start again: use Quit & Reopen on the setup card, or quit the app and open it again. If a switch looks on but nothing works, for example after an app update, turn the switch off and on again in System Settings. If that does not help, remove OCR AutoClicker from the list with the minus button and add it again."),
                HelpStep(4, heading: "“Click skipped” in the log",
                         "The app never clicks blind. It skips the click when another window covers the spot, when the click spot is covered by this app’s own window, or when the target is hidden, minimized or has moved. Bring the target window to the front, then try again."),
                HelpStep(5, heading: "“Choose a target window first”, “Pick the window again” or “Target window not found”",
                         "Press Choose Window… (or Choose Display…) and click the window in the macOS picker, or switch to Region or Full Screen. macOS forgets the choice when the app quits, and when the window closes or its app quits. A minimized window sends no pictures: open it again."),
                HelpStep(6, heading: "“Capture failed”",
                         "No picture arrived from the chosen window. Choose it again in the macOS picker. The app needs no Screen Recording."),
                HelpStep(7, heading: "I need to stop it right now",
                         "Press \(HotkeyDisplay.current) from any app, or ⌘. in the app. You can also press Stop, or quit the app."),
                HelpStep(8, heading: "Still stuck?",
                         "Write to \(SupportContact.address). Use Help, Contact Support… in the menu bar, or the buttons at the bottom of this window. The email starts with your app version and macOS version, and nothing else about your Mac."),
        ]
        #if MAS
        steps.append(HelpStep(9, heading: "Clicks are skipped with “covered” in the log",
                              "The App Store edition can’t bring windows forward. Keep the target window visible and on top while it runs."))
        #endif
        return HelpContent(intro: "Find your problem below and try the fixes in order.", steps: steps, numbered: false)
    }

    private static var shortcuts: HelpContent {
        HelpContent(
            intro: "These keys work in the main window unless noted.",
            steps: [],
            numbered: false,
            shortcuts: [
                ("⌘N", "New project"),
                ("⌘↩", "Add action"),
                ("⌘R", "Start"),
                ("⌘.", "Stop"),
                ("⌃⌥⌘S", "Start or stop from any app (default; you can change it in Settings, under Hotkey)"),
                ("⌘,", "Settings"),
                ("⌘?", "Open this Help"),
                ("Delete", "Remove the selected actions in the list (Undo appears below the list)"),
                ("Return, Esc", "In the action editor: Return adds or saves, Esc cancels"),
                ("Esc", "While drawing a region: cancel"),
            ])
    }
}

// MARK: - Router

/// Which guide the Help window shows. Set it, then open the window.
@MainActor
final class HelpRouter: ObservableObject {
    static let shared = HelpRouter()
    @Published var selection: HelpGuide = .gettingStarted
}

/// Support contact: one place that builds the mail draft. The only data it adds
/// is the app version, build number and macOS version.
enum SupportContact {
    static let address = DesignTokens.Brand.supportEmail
    static let subject = "\(DesignTokens.Brand.name) support"

    static var diagnostics: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return "App version: \(version) (\(build)), macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
    }

    static var mailtoURL: URL {
        var c = URLComponents()
        c.scheme = "mailto"
        c.path = address
        c.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: "\n\n--\n\(diagnostics)\n"),
        ]
        return c.url ?? URL(string: "mailto:\(address)")!
    }

    static func compose() { NSWorkspace.shared.open(mailtoURL) }

    static func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
    }
}

enum HelpWindow {
    static let id = "help"
    static var title: String { "\(DesignTokens.Brand.name) Help" }
}

// MARK: - Entry points

/// Small "?" button that opens the Help window at a guide.
struct HelpButton: View {
    let guide: HelpGuide
    let tooltip: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button {
            HelpRouter.shared.selection = guide
            openWindow(id: HelpWindow.id)
        } label: {
            Image(systemName: "questionmark.circle")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Help: \(guide.title)")
        .accessibilityIdentifier("helpButton-\(guide.rawValue)")
        .help(tooltip)
    }
}

/// The Help menu item. A `Commands` body cannot read `openWindow` directly
/// from a plain Button, so the item is its own tiny view.
struct HelpMenuItem: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // tooltip-exempt: menu-bar item (shown in the Help menu, not a view with a hover area)
        Button(HelpWindow.title) {
            HelpRouter.shared.selection = .gettingStarted
            openWindow(id: HelpWindow.id)
        }
        .keyboardShortcut("?", modifiers: .command)
    }
}

// MARK: - Window content

struct HelpView: View {
    @ObservedObject private var router = HelpRouter.shared

    private enum Layout {
        static let sidebarMin: CGFloat = 200
        static let sidebarIdeal: CGFloat = 230
        static let readingWidth: CGFloat = 640
        static let numberBadge: CGFloat = 28
    }

    var body: some View {
        VStack(spacing: 0) {
            splitBody
            Divider()
            supportFooter
        }
        .frame(minWidth: 760, minHeight: 480)
        .accessibilityIdentifier("helpWindow")
    }

    /// Visible from every guide.
    private var supportFooter: some View {
        HStack(spacing: DesignTokens.Spacing.m) {
            Text("Need more help? Write to")
                .font(DesignTokens.TypeRamp.instruction)
                .foregroundStyle(DesignTokens.Text.secondary)
            Text(SupportContact.address)
                .font(DesignTokens.TypeRamp.instruction.bold())
                .textSelection(.enabled)
                .accessibilityIdentifier("helpSupportAddress")
                .help("The support email address. You can select and copy it.")
            Spacer()
            Button {
                SupportContact.compose()
            } label: {
                Label("Write an email", systemImage: "envelope")
            }
            .accessibilityIdentifier("helpWriteEmailButton")
            .help("Open a new email to support in your mail app. It includes your app and macOS version.")
            Button {
                SupportContact.copyAddress()
            } label: {
                Label("Copy address", systemImage: "doc.on.doc")
            }
            .accessibilityIdentifier("helpCopyAddressButton")
            .help("Copy the support email address so you can paste it anywhere")
        }
        .padding(.horizontal, DesignTokens.Spacing.l)
        .padding(.vertical, DesignTokens.Spacing.s)
        .background(.bar)
    }

    private var splitBody: some View {
        HSplitView {
            List(selection: Binding<HelpGuide?>(
                get: { router.selection },
                set: { if let new = $0 { router.selection = new } }
            )) {
                ForEach(HelpGuide.allCases) { guide in
                    Label(guide.title, systemImage: guide.symbol)
                        .tag(guide)
                        .accessibilityIdentifier("helpGuide-\(guide.rawValue)")
                        .help("Open the guide “\(guide.title)”")
                }
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("helpGuideList")
            .frame(minWidth: Layout.sidebarMin, idealWidth: Layout.sidebarIdeal, maxWidth: 320)

            detail(for: router.selection)
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detail(for guide: HelpGuide) -> some View {
        let content = HelpContentCatalog.content(for: guide)
        return ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.l) {
                Text(guide.title)
                    .font(DesignTokens.TypeRamp.pageTitle)
                    .accessibilityIdentifier("helpGuideTitle")
                Text(content.intro)
                    .font(DesignTokens.TypeRamp.instruction)
                    .foregroundStyle(DesignTokens.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("helpGuideIntro")
                Divider()
                ForEach(content.steps) { step in
                    stepView(step, numbered: content.numbered)
                }
                if !content.shortcuts.isEmpty {
                    shortcutTable(content.shortcuts)
                }
            }
            .frame(maxWidth: Layout.readingWidth, alignment: .leading)
            .padding(DesignTokens.Spacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(guide)
        .accessibilityIdentifier("helpDetail")
    }

    private func stepView(_ step: HelpStep, numbered: Bool) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.m) {
            if numbered {
                Text("\(step.id)")
                    .font(.callout.bold().monospacedDigit())
                    .frame(width: Layout.numberBadge, height: Layout.numberBadge)
                    .background(Circle().fill(Color.accentColor.opacity(0.15)))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.s) {
                if let heading = step.heading {
                    Text(heading)
                        .font(DesignTokens.TypeRamp.section)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(step.text)
                    .font(DesignTokens.TypeRamp.body)
                    .fixedSize(horizontal: false, vertical: true)
                if let name = step.image {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        helpImage(name, caption: step.caption)
                        if let caption = step.caption {
                            Text(caption)
                                .font(.caption)
                                .foregroundStyle(DesignTokens.Text.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("helpStep-\(step.id)")
    }

    @ViewBuilder
    private func helpImage(_ name: String, caption: String?) -> some View {
        if NSImage(named: name) != nil {
            Image(name)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: Layout.readingWidth - Layout.numberBadge - DesignTokens.Spacing.m)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.small))
                .overlay(RoundedRectangle(cornerRadius: DesignTokens.Radius.small)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .accessibilityLabel(caption ?? "Screenshot")
                .accessibilityIdentifier("helpImage-\(name)")
        }
    }

    private func shortcutTable(_ rows: [(keys: String, meaning: String)]) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.m) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.l) {
                    Text(row.keys)
                        .font(.body.monospaced().bold())
                        .frame(width: 120, alignment: .leading)
                    Text(row.meaning)
                        .font(DesignTokens.TypeRamp.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("helpShortcut")
            }
        }
    }
}
