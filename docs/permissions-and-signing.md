# Permissions & Signing — how it works and every gotcha we hit

This app needs one macOS TCC permission (TCC = the Transparency, Consent & Control
database behind System Settings → Privacy & Security):

| Permission | Used for | Detection | Takes effect |
|---|---|---|---|
| **Accessibility** | Posting synthetic clicks/gestures (`CGEvent`) | `AXIsProcessTrusted()` — non-prompting, updates live | Immediately (~2 s poll). |

**There is no Screen Recording permission (macOS 14+, both editions).** Capture goes only
through the macOS system picker (`SCContentSharingPicker`) plus one `SCStream`
(`Engine/PickerCapture.swift`). The user chooses a window or a display with
**Choose Window…** / **Choose Display…**; the app only receives pictures of that choice, so
macOS never shows the "<app> is requesting to bypass the system private window picker…"
alert and `CGPreflightScreenCaptureAccess()` stays false while capture works (measured).
How it behaves:

- **Re-pick after every launch.** The picker's filter does not survive a relaunch. A saved
  window/region/display target keeps its name but shows **Choose Window…** /
  **Choose Display…**; pressing Start (or Capture Now) with no live selection opens the picker first.
- **Frames only while needed.** One stream runs during Capture Now and during a run, then
  stops, so the menu-bar screen-sharing indicator is shown only while the app captures.
- **Only the exact filter object the picker delivers works.** The same filter with a
  screenshot call fails with `-3801`, and so does a filter rebuilt from the picker's
  `SCWindow`; `SCShareableContent` fails with `-3801` without the permission. The app calls none of them.
- **Window geometry for clicks** comes from `CGWindowListCopyWindowInfo` on the picked window
  id, which returns bounds without the permission (the click guard already used it).
- **Target gone** (window closed, app quit): the stream stops with `-3815`; the app drops the
  selection, logs it, stops the run and shows "Pick the window again". A minimized window delivers no frames.
- **Resize:** a resize keeps the configured pixel size, so the app watches the live bounds and calls `updateConfiguration`.
- **macOS 13 (direct download only):** there is no system picker (and no bypass alert), so the old
  `CGWindowList` list and capture remain, behind `#unavailable(macOS 14)`. The first-run guide shows no
  Screen Recording row there; macOS asks on the first capture by itself. [UNVERIFIED on a real macOS 13 machine.]

## Two build flavors

| | Developer ID (Debug / Release) | Mac App Store (`Release-MAS`, compile flag `MAS`) |
|---|---|---|
| Sandbox | off | on |
| Input permission shown | **Accessibility**, checked with `AXIsProcessTrusted()` (live) | **Mouse Control** (still listed under Privacy & Security → Accessibility), checked with `CGPreflightPostEventAccess()`; it can lag a fresh grant until relaunch, so keep the Quit & Reopen button |
| Raise a window before clicking | `NSRunningApplication.activate` plus an AX raise of the matching window | `NSRunningApplication.activate` only (AX is not available in the sandbox) |
| Automation row (Apple Events) | shown for the iPhone Mirroring target | never shown; no Apple Events at all |
| Bundle path, Reveal in Finder, Copy Path, manual `+` / ⌘⇧G steps | shown | shown (same code) |

The two flavors do not share TCC grants (different signatures); a user who installs both grants twice.

## In-app onboarding behavior

- Polls the **live** grant state every 2 s (and on app re-activation) — no cached values.
- If the permission is missing, the onboarding overlay re-surfaces automatically
  (not after **Skip for now**: that is honoured for the rest of the session).
- The card never grows taller than the window: the content scrolls and **Skip for now** /
  **Continue** stay pinned. The `.app` file name is always shown on its own line above the path.
- With the iPhone Mirroring target selected, an **Automation** row covers the Apple Events
  permission for System Events.
- States the global start/stop hotkey (default **⌃⌥⌘S**, rebindable in Settings → Hotkey).
- Shows the app's **exact bundle path** with Reveal-in-Finder / Copy Path buttons and
  numbered steps for the manual add: System Settings list → **+** → **⌘⇧G** → paste →
  Open → switch ON.
- Explains the **re-authorize** recovery: macOS binds a grant to the app's code
  signature; after an update the switch can read "on" while the current build is
  still denied — toggle it OFF and back ON.

## Gotchas (all hit during development — verified, not theoretical)

1. **Never enumerate windows or take screenshots on macOS 14+.** `SCShareableContent`,
   `CGWindowListCreateImage` and `SCScreenshotManager` make macOS show the "bypass the
   system private window picker" alert. The Mac App Store binary must not contain those
   names (gate P1: `strings` on the binary).
2. **Ad-hoc-signed dev builds lose their grants on every rebuild.** An ad-hoc
   signature's only identity is the build's code hash (CDHash), and TCC pins the
   grant to it — each rebuild voids the grant, forcing the off/on dance. Fix: the
   Debug config sets `DEVELOPMENT_TEAM` so local builds sign with a stable Apple
   Development identity; grants then survive rebuilds. (Shipped Developer ID builds
   always had a stable identity — end users grant once.)
3. **Keep exactly one copy of the app on disk.** With several same-bundle-id copies
   (dist/, build/, DerivedData, /Applications), macOS's "Quit & Reopen" prompt may
   relaunch a stale copy, and Accessibility grants land on the wrong binary. Install
   to `/Applications` and delete build copies.
4. **`ScreenCaptureKit` frames are point-size by default.** With a default
   `SCStreamConfiguration` the stream delivers a downscaled (point-size)
   frame — e.g. 1920×1080 on a 2× display whose real pixels are 3840×2160. All
   stored references and action coordinates in this app are **native pixels**, so
   the stream is configured with `width/height = contentRect × pointPixelScale`.
5. **Coordinate convention:** action `x/y` are in **capture-image pixel space**
   (what the position picker writes and the matcher compares). The preview marker
   maps them picture-relative; keep any new capture path at native pixel scale or
   positions will drift by the display's scale factor.
6. **Full-screen/region captures and the app's own windows.** The picker is told to
   exclude this app's bundle id (`excludedBundleIDs`), so the app is not offered as a
   choice. A display pick, however, is the picker's own filter: whether the app's own windows
   appear inside a display stream is [UNCONFIRMED]. On macOS 13 the legacy path still composites without the app's windows.

## Signing & distribution

- **Debug (local dev):** `DEVELOPMENT_TEAM` on the Debug config → stable Apple
  Development signing (see gotcha 2). CLI builds that can't use Xcode's automatic
  signing can build ad-hoc and re-sign:
  `codesign --force --deep --options runtime --entitlements "macOS AutoClicker/App/MacOSAutoClicker.entitlements" --sign "Apple Development: …" <app>`
- **Release:** Developer ID + notarization via `scripts/sign-notarize.sh` (locally)
  or the tag-triggered GitHub workflow.
- **Mac App Store / TestFlight:** the `Release-MAS` configuration and the
  `macOS AutoClicker (MAS)` scheme build a sandboxed edition (entitlements:
  `MacOSAutoClicker-MAS.entitlements`; Team `H3425WJ3TM`; minimum macOS 14.0; version
  1.0). The earlier claim that the sandbox prohibits capture and synthetic input was
  wrong for this app: a sandboxed process was measured capturing another app's window
  and landing clicks on it, but bringing a covered window to the front with
  `NSRunningApplication.activate` did not work in the sandbox (see
  `docs/mac-app-store.md` section 7); the app then skips the click with a warning. Check a build with `scripts/appstore/mas-build-check.sh`. App Review
  risk (guideline 2.4.5) remains and is covered in `docs/mac-app-store.md`.
- **Developer ID:** a notarized DMG (same model as Keyboard Maestro, BetterTouchTool,
  Hammerspoon) keeps the full feature set, including iPhone Mirroring AppleScript.
