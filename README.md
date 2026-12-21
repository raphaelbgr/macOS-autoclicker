# 🎯 OCR AutoClicker

A native macOS automation tool that watches your screen and clicks automatically when conditions are met. Built in Swift + SwiftUI for macOS 13 (Ventura) and later.

> **by Raphael BGR** · [github.com/raphaelbgr](https://github.com/raphaelbgr)

## What it does

OCR AutoClicker captures a target — any **window**, a **screen region**, or a **full display** — compares it against reference screenshots you provide, and executes click actions automatically when the screen matches.

### Three targeting modes

| Mode | Use case |
|---|---|
| **Window** | Pick any open window with the macOS system picker (**Choose Window…**). Clicks and captures stay locked to that window. |
| **Region** | Draw a rectangle on screen. Works on anything visible. |
| **Full Screen** | Capture and click anywhere on a display, picked with **Choose Display…**. Multi-monitor aware. |

### Match methods

- **Pixel-exact SSIM (default)** — Accelerate/vImage structural similarity, the same algorithm the original Python app used (scikit-image), so imported projects and their thresholds behave identically.
- **Visual (featurePrint)** — Apple Vision `VNGenerateImageFeaturePrintRequest`. Semantic, robust to minor UI shifts; switchable per project.
- **OCR text** — `VNRecognizeTextRequest` triggers an action when specific text appears on screen. The editor OCR-scans each reference and offers the detected strings as one-click chips.

### Actions

Nine mouse gestures — **Click, Double, Triple, Right, Middle click, Long press, Drag (start → end), Scroll up / down** — all posted as real `CGEvent`s, plus the iPhone-Mirroring-only **Open app / Close app** commands. Actions fire on screen match or **chained after another action** (with per-action delay); chains cascade with cycle protection.

### Live feedback

The right-hand pane shows the live capture (~1 fps) with a **red reticle ripple marking the exact clicked spot** of each fired action, a transient "Fired: … at (x, y)" caption, and a color-coded activity log. The timeline offers a **Sort by activity** switch that floats the most recently fired action to the top with a fade highlight. Full-screen and region captures **exclude the app's own windows**, so the UI never pollutes references or matching. Every control in the app has an explanatory hover tooltip.

## Featured use case: iPhone Mirroring

The original version of this app targeted Apple's **iPhone Mirroring** feature. That capability is preserved as a first-class preset: select "iPhone Mirroring" as your target and you unlock extra actions — **Home**, **App Switcher**, **Spotlight**, plus **Open App** / **Close App** lifecycle controls driven via AppleScript.

See [`docs/iphone-mirroring-guide.md`](docs/iphone-mirroring-guide.md) for the tutorial.

## Requirements

- **macOS 13.0** (Ventura) or later (**14.0** for the Mac App Store edition)
- One macOS permission, granted on first launch. There is **no Screen Recording permission**: the app captures only what you pick in the macOS system picker, so macOS never shows the "bypass the system private window picker" alert. macOS forgets the pick when the app quits, so a saved target shows **Choose Window…** again after each launch (Start opens the picker first). While the app is capturing, macOS shows its screen-sharing indicator in the menu bar.
  - **Accessibility** — to synthesize clicks (detected live, within ~2s of granting). In the Mac App Store edition this is the click-posting permission only, shown as "Mouse Control" in the onboarding.

The onboarding screen polls the real grant state every 2 seconds, shows the app's exact bundle path with Reveal/Copy buttons for the manual "+" add flow, and explains the off-and-on re-authorize step for grants that go stale after an update. See [`docs/permissions-and-signing.md`](docs/permissions-and-signing.md) for the details and gotchas.

## Help

Choose **Help, OCR AutoClicker Help** (⌘?) for an in-app Help window with eight guides, each with numbered steps and screenshots of the real app in Light and Dark: Getting started, Choose what to watch, Add an action, When actions fire, Run and stop, Projects, Troubleshooting, and Keyboard shortcuts. The small **?** buttons in the main window header, the project list and the action editor open the guide for what you are looking at. Every control has a plain-language hover tooltip, and the Help window, the Help menu (**Contact Support…**) and the About panel carry the support address, autoclicker@fastsoftware.uk. The mail draft starts with the app version and macOS version and nothing else.

How it is built and kept honest:

- Guide text lives in `macOS AutoClicker/UI/HelpWindow.swift`. Sentences that differ between the direct-download and Mac App Store editions are chosen with the `ActionType.openApp.isAvailableInThisBuild` flag, so the Help is true for both.
- Screenshots are asset-catalog image sets named `help-<topic>-<n>` (Light and Dark variants) in `Resources/Assets.xcassets`. They are captured from a UI test against the sample project made by `-uitest-seed demo` (see [`docs/testing.md`](docs/testing.md)).
- `python3 scripts/check-tooltips.py "macOS AutoClicker/UI" "macOS AutoClicker/App"` fails when an interactive control has no `.help(...)` tooltip (`--self-test` checks the checker). A rare exception is marked with a `// tooltip-exempt: <reason>` comment.

## Emergency stop

Control+Option+Command+S toggles automation from any app (default, rebindable in Settings → Hotkey). Inside the app, Command+. also stops.

## Distribution

Today: notarized Developer ID app, distributed as a DMG via GitHub Releases.

Two build flavors come from one Xcode target:

| | Developer ID (Debug / Release) | Mac App Store (`Release-MAS`) |
|---|---|---|
| Scheme | `macOS AutoClicker` | `macOS AutoClicker (MAS)` |
| App Sandbox | off | on (`MacOSAutoClicker-MAS.entitlements`: sandbox + user-selected files only) |
| Minimum macOS | 13.0 (macOS 13 keeps a legacy window list; 14+ uses the system picker) | 14.0 (system picker + ScreenCaptureKit stream only, no window enumeration, no `CGWindowListCreateImage`) |
| Compile flag | none | `MAS` |
| Clicks | `CGEvent`, permission checked with `AXIsProcessTrusted` | `CGEvent`, permission checked with `CGPreflightPostEventAccess` |
| iPhone Mirroring | window target plus Home / App Switcher / Spotlight / Open app / Close app (AppleScript) | window target only (capture and clicks); the AppleScript actions are not available |
| Apple Events | yes | none (no entitlement, no usage key) |

The Mac App Store flavor is built and checked with `scripts/appstore/mas-build-check.sh` (prints `MAS_BUILD_OK`). It is not submitted yet; the research, the change list and the sandbox test evidence are in [`docs/mac-app-store.md`](docs/mac-app-store.md), and the permission differences are in [`docs/permissions-and-signing.md`](docs/permissions-and-signing.md).

## Privacy

**The app never makes network connections.** All image matching, OCR, and click logic runs locally using Apple frameworks (Vision, Accelerate, ScreenCaptureKit, CoreGraphics). The single third-party dependency is [`KeyboardShortcuts`](https://github.com/sindresorhus/KeyboardShortcuts) (MIT, zero transitive deps, source-audited — no networking). SSIM / template matching are implemented in-house on Accelerate rather than pulling in unauditable binary-only OpenCV wrappers.

## Development

```bash
open "macOS AutoClicker.xcodeproj"
```

Requires Xcode 15+ (developed on Xcode 26 / Swift 6.3). Bundle ID: `com.fastsoftware.mac-autoclicker`.

### Build from the command line

```bash
./scripts/build.sh           # Release build → dist/macOS AutoClicker.app
./scripts/make-dmg.sh        # Pack into dist/macOS AutoClicker.dmg
```

### UI tests

Two XCUITest suites (32 tests: 16 smoke, 16 combination): a smoke suite covering the main flows and storage isolation, and a combination suite asserting the action editor's conditional UI across the full trigger × action matrix. Seven additional unit tests cover persistence isolation without launching the app.

```bash
xcodebuild -project "macOS AutoClicker.xcodeproj" -scheme "macOS AutoClicker" \
  -destination 'platform=macOS' test
```

macOS gates UI automation behind an interactive authorization that re-locks periodically: if the run fails with "Timed out while enabling automation mode", run the tests once from Xcode (⌘U) and authenticate, then CLI runs work. UI tests use a separate temporary store and onboarding preferences for each test; resetting tests leaves your projects and logs intact. See [`docs/testing.md`](docs/testing.md) for isolation details, unit-test commands, and local signing overrides.

### Distribution (notarized DMG)

For a Gatekeeper-clean release, sign with a Developer ID Application certificate and submit to Apple's notary service:

```bash
export MAC_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export APPLE_ID="you@example.com"
export APPLE_TEAM_ID="ABCDE12345"
export APPLE_APP_PASSWORD="xxxx-xxxx-xxxx-xxxx"  # app-specific password
./scripts/build.sh
./scripts/sign-notarize.sh   # codesign + notarytool + staple
./scripts/make-dmg.sh
```

Tag pushes (`git tag v0.1.0 && git push origin v0.1.0`) trigger [.github/workflows/release.yml](.github/workflows/release.yml), which runs the same pipeline on GitHub-hosted macOS runners and publishes a draft GitHub Release with the DMG attached.

### CI secrets (set under Settings → Secrets → Actions)

| Secret | Purpose |
|---|---|
| `APPLE_DEVID_CERT_BASE64` | Developer ID Application `.p12`, base64-encoded |
| `APPLE_DEVID_CERT_PASSWORD` | Password for the `.p12` |
| `MAC_SIGNING_IDENTITY` | `codesign --sign` identity string |
| `APPLE_ID` / `APPLE_TEAM_ID` / `APPLE_APP_PASSWORD` | `notarytool` credentials |

If these aren't set, the workflow produces an unsigned dev build instead.

## Architecture

```
macOS AutoClicker/
├── App/                  # @main SwiftUI app, scene, entitlements, Info.plist
├── Models/               # ClickAction, Timeline, Project, TargetSpec, etc.
├── Engine/               # AutomationEngine, capture, recognition, click, OCR
├── UI/                   # SwiftUI views (NavigationSplitView shell)
├── Theme/                # Semantic design tokens (system-native styling)
└── Resources/            # Assets, icon
```

Native Apple frameworks only — no Python, no OpenCV. Vision + ScreenCaptureKit + Accelerate + CGEvent.

## License

MIT — see [LICENSE](LICENSE).
