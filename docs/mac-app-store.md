# Mac App Store path: macOS OCR AutoClicker

Researched 2026-12-10. Sources are Apple primary sources unless labeled otherwise. "UNVERIFIED" means I could not confirm it from a primary source in this session.

## 1. Verdict

1. **Technically feasible with a separate sandboxed build.** Screen capture (with the Screen Recording grant), event posting (`CGEvent.post` under its own PostEvent privilege), KeyboardShortcuts, and file import/export all have sandbox-compatible paths. The README line "sandboxing prohibits screen capture and synthetic input" is wrong for event posting, per Apple DTS.
2. **The iPhone Mirroring preset cannot ship as it is.** It drives System Events GUI scripting. That needs an Apple Events temporary exception plus Accessibility, and both the sandbox and App Review push back on each.
3. **Biggest risk is App Review, not the sandbox.** Reviewers have rejected `CGEvent.post` apps under 2.4.5 as "Accessibility used for non-accessibility purposes", even though DTS calls PostEvent a separate privilege. Other autoclickers are live on the store, so approval is possible but not certain. Plan for at least one rejection and appeal round.

## 2. Evidence table

| # | Claim | Source | Verified? |
|---|-------|--------|-----------|
| E1 | 2.4.5(i): Mac App Store apps "must be appropriately sandboxed". (ii) Must be built with Xcode, with no third-party installers. (iii) No auto-launch at login without consent. (iv) No downloading of extra code. (vi) No license keys or own copy protection. (vii) Updates only through the Mac App Store. (viii) No deprecated technologies. | https://developer.apple.com/app-store/review/guidelines/#2.4.5 | Yes (quoted) |
| E2 | App Sandbox is "a requirement for distributing your app on the App Store". Restricted activities include "Use of accessibility APIs in assistive apps", "Sending Apple Events to arbitrary apps", "Simulating user input in Open and Save dialogs" and "Terminating other running apps". | https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox | Yes (doc JSON) |
| E3 | Quinn (DTS), Jun 2025: "You can post events using `CGEvent.post(…)`. That uses its own privilege, one that's also compatible with App Sandbox… shows up in the UI as … Accessibility, it doesn't give you complete accessibility access. It's just limited to posting events." | https://developer.apple.com/forums/thread/789896 | Yes |
| E4 | Quinn (DTS), Oct 2025: posting a CGEvent triggers the TCC alert, or you can call `CGPreflightPostEventAccess` / `CGRequestPostEventAccess`. | https://developer.apple.com/forums/thread/789896 | Yes |
| E5 | Quinn (DTS), Apr 2025: "It's not possible for a sandboxed app to use the Accessibility privilege [without temporary exception entitlements]." Input Monitoring through `CGEventTap` does work. DTS does not speak for App Review. | https://developer.apple.com/forums/thread/780626 | Yes |
| E6 | Quinn (DTS), 2015: "There's no point filing an enhancement request for access to CGEventPost because such access would allow your app to defeat the sandbox." This is superseded by E3. In 2022 he added that TCC-gated privileges became available to sandboxed apps from 10.15. | https://developer.apple.com/forums/thread/28605 | Yes (historical) |
| E7 | App Review rejected a sandboxed clipboard manager twice under 2.4.5 for `CGEvent.post`, as "Accessibility for non-accessibility purposes". | https://developer.apple.com/forums/thread/820594 (page blocked; seen in search snippet only) | Partly: title and snippet only, UNVERIFIED full text |
| E8 | Rejection text, 2026: "Guideline 2.4.5 … The app requests access to Accessibility features on macOS but does not use these features for accessibility purposes… Apps may not use features designed to increase accessibility for other purposes." | https://developer.apple.com/forums/thread/820676 (developer quoting App Review; no Apple reply) | Yes, as the developer's quote |
| E9 | A DTS answer on window control says nothing has changed for Accessibility in the sandbox. The System Events `window.position` scripting target offers "limited utility" and likely doesn't work: "Apple has been increasingly locking down this sort of thing." | https://developer.apple.com/forums/thread/854881 | Yes |
| E10 | Apple Events temporary exception = `com.apple.security.temporary-exception.apple-events` (array of bundle IDs). You must justify it in App Store Connect. `scripting-targets` is the preferred route, but only for apps that publish scripting access groups. | https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/AppSandboxTemporaryExceptionEntitlements.html , .../EnablingAppSandbox.html | Yes |
| E11 | iPhone Mirroring's bundle ID is `com.apple.ScreenContinuity`. Its bundle has no `.sdef` and no `NSAppleScriptEnabled`, so it offers no scripting access groups. The app's controller actually targets **System Events** (GUI scripting), not iPhone Mirroring. | Local check: `defaults read "/System/Applications/iPhone Mirroring.app/Contents/Info"`, `ls Contents/Resources`, `Engine/IPhoneMirroringController.swift` | Yes (local, macOS 27.2) |
| E12 | Search results report an App Review rejection under 2.4.5(i) for an app needing System Events, and a TestFlight rejection for an Apple Events temporary exception for Finder/Terminal. | https://developer.apple.com/forums/thread/823455 , https://developer.apple.com/forums/thread/852292 | UNVERIFIED (429 on fetch; search snippet only) |
| E13 | KeyboardShortcuts README: "It's fully sandboxed and Mac App Store compatible." | https://github.com/sindresorhus/KeyboardShortcuts | Yes |
| E14 | ScreenCaptureKit in a sandboxed MAS app works with the Screen Recording grant. | https://developer.apple.com/forums/thread/728140 (non-Apple reply only) | UNVERIFIED: no DTS statement found. Must be tested with a sandboxed build. |
| E15 | `CGWindowListCreateImage` is `SCREEN_CAPTURE_OBSOLETE(10.5,14.0,15.0)` (deprecated in 14, obsoleted in 15) | Local SDK header `CoreGraphics.framework/Headers/CGWindow.h:271-274` | Yes |
| E16 | Mac App Store autoclickers are live: RapidClick ($2.99, Pilotmoon, last update 2021, uses Accessibility permission); Auto Clicker Manager (IAP + subscription, v1.0.10 in Nov 2025, "requires the Accessibility API to perform clicks"); Tap Bot (subscription and lifetime IAP, v2.10.x Dec 2025); Auto Macro (one-time $0.99 IAP); iAutoclicker ($3.99); KeyAutoClicker (free). | https://apps.apple.com/us/app/rapidclick/id419891002?mt=12 , https://apps.apple.com/app/id6757005856 , https://apps.apple.com/us/app/tap-bot-auto-click-refresh/id6444782835 , https://apps.apple.com/us/app/auto-macro/id1616527621 , https://apps.apple.com/us/app/iautoclicker/id1457566094 , https://apps.apple.com/us/app/keyautoclicker/id6447110146 | Listings: yes. Sandbox status of each: UNVERIFIED (check with `codesign -d --entitlements -`). None found doing OCR or screen matching. |
| E17 | Not all MAS apps are sandboxed; some predate the requirement. Check with `codesign -d --entitlements -`. | https://developer.apple.com/forums/thread/707680 (Quinn, Sep 2025) | Yes |
| E18 | Required-reason API declarations apply to "iOS, iPadOS, tvOS, visionOS, or watchOS". The privacy manifest's data-collection section applies "on all platforms", and required reasons only on those five. So macOS is **not** in scope for required reasons. | https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api , https://developer.apple.com/documentation/bundleresources/privacy-manifest-files | Yes (doc JSON) |
| E19 | Data "processed only on device is not 'collected' and does not need to be disclosed", so "Data Not Collected" fits this app. | https://developer.apple.com/app-store/app-privacy-details/ | Yes |
| E20 | 5.1.1(i): every app needs a privacy policy link in App Store Connect **and** inside the app. | https://developer.apple.com/app-store/review/guidelines/#5.1.1 | Yes |
| E21 | 2.5.14: explicit consent plus "a clear visual and/or audible indication" when recording the screen or user input. | https://developer.apple.com/app-store/review/guidelines/#2.5.14 | Yes |
| E22 | 3.1.1: unlocking features must use In-App Purchase. License keys are not allowed. | https://developer.apple.com/app-store/review/guidelines/#3.1.1 | Yes |
| E23 | `ITSAppUsesNonExemptEncryption` = NO when the app uses no encryption or only exempt encryption. This skips the per-version compliance questions. | https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations | Yes |
| E24 | Mac screenshots must be 16:10, one of 1280x800, 1440x900, 2560x1600 or 2880x1800. Format .jpeg/.jpg/.png, no alpha channel, 1 to 10 images. Required for Mac apps. | https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/ | Yes |
| E25 | A Support URL is required and must lead to real contact information. Review Notes hold up to 4000 bytes. | https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/ | Yes |
| E26 | Paid apps require the Account Holder to accept the Paid Apps Agreement (Tax and Banking). There are up to 800 price points by default, plus 100 higher points on request. Apple adjusts prices from a base country across 175 storefronts. Pricing must be set before submission. | https://developer.apple.com/help/app-store-connect/manage-app-pricing/set-a-price | Yes |
| E27 | Small Business Program: 15% commission on paid apps and IAP. Eligible at ≤ US$1M proceeds in the prior calendar year (new developers qualify). Enrollment requires the Paid Apps agreement. | https://developer.apple.com/app-store/small-business-program/ | Yes |
| E28 | Container migration: a `container-migration.plist` with `Move` and `${ApplicationSupport}` moves existing files into the container on first sandboxed launch. | https://developer.apple.com/documentation/security/migrating-your-app-s-files-to-its-app-sandbox-container | Yes |
| E29 | Open/Save panels extend the sandbox to the selected URL, and recursively to a selected folder. This needs User Selected File Read/Write. | https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox | Yes |
| E30 | A Mac App Store build and a local Xcode build on the same Mac can have different designated requirements, so macOS asks again for container access. | Same as E29 | Yes |
| E31 | Mac Installer Distribution signs the .pkg for MAS. It is not interchangeable with Apple Distribution (DTS). Developer ID Installer is for outside the store. | https://developer.apple.com/forums/thread/740423 , https://developer-rno.apple.com/help/account/reference/certificate-types | Partly (search snippet plus DTS quote) |
| E32 | The Mac App Store icon is 1024x1024 ("App Store - 2x" well), and macOS needs every size supplied. | https://developer.apple.com/tutorials/data/documentation/xcode/configuring-your-app-icon.md ; HIG app icons | Partly (search snippet). The repo has `icon_512x512@2x.png`, which is 1024 px. |
| E33 | Developer ID builds must be notarized, which requires hardened runtime. | https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution | UNVERIFIED (page body did not render; standard practice) |
| E34 | Fees of Paddle, Gumroad or Lemon Squeezy | none fetched | UNVERIFIED. Check each vendor's pricing page. |

## 3. Required code changes (sandboxed MAS flavor)

| File | Change |
|------|--------|
| `macOS AutoClicker/App/MacOSAutoClicker.entitlements` | Keep this file for Developer ID. Add `MacOSAutoClicker-MAS.entitlements` with `com.apple.security.app-sandbox` = true and `com.apple.security.files.user-selected.read-write` = true. Add `com.apple.security.files.bookmarks.app-scope` only if folder access must persist (see Project.swift). **Leave out** `automation.apple-events` and every temporary exception. Drop the misleading `allow-unsigned-executable-memory=false` comment ("CGEvent posting requires this"); E3 shows no entitlement is involved. |
| `macOS AutoClicker.xcodeproj/project.pbxproj` | Add a `Release-MAS` build configuration and a `macOS AutoClicker (MAS)` scheme. Set `CODE_SIGN_ENTITLEMENTS` to the MAS file, `SWIFT_ACTIVE_COMPILATION_CONDITIONS += MAS`, `CODE_SIGN_STYLE` Automatic with Apple Distribution. Keep `ENABLE_HARDENED_RUNTIME=YES` and the same bundle ID `com.fastsoftware.mac-autoclicker`. Leave existing Debug/Release (Developer ID) untouched, per the AGENTS.md signing rule. |
| `macOS AutoClicker/App/Info.plist` | Add `ITSAppUsesNonExemptEncryption` = NO (the app has no network or crypto, E23). For MAS, remove `NSAppleEventsUsageDescription` (or set it per configuration). Optionally replace the GitHub copyright line with the store seller name. |
| `PrivacyInfo.xcprivacy` (new, app target resources) | `NSPrivacyTracking` = false, `NSPrivacyCollectedDataTypes` = []. Required-reason APIs are not mandatory on macOS (E18). Declaring `NSPrivacyAccessedAPICategoryUserDefaults` / `CA92.1` costs nothing and future-proofs the app. |
| `macOS AutoClicker/Engine/IPhoneMirroringController.swift` | Under `#if MAS`, remove the System Events scripting (`sendCommand`, `typeText`, `activate`). Replacement: activate iPhone Mirroring with `NSRunningApplication.activate`, then post keyboard shortcuts and typing through `CGEvent` (the PostEvent privilege). The menu shortcuts are UNVERIFIED; read them from the app's View menu before coding. If no shortcuts exist, hide the Home, App Switcher and Spotlight actions in the MAS flavor. |
| `macOS AutoClicker/Engine/AutomationEngine.swift` (lines ~298-320) | Route the iPhone actions through the new MAS path, or compile them out with `#if MAS`. |
| `macOS AutoClicker/Engine/ScreenCapture.swift` | (a) `activateViaAppleScript` (line 439) sends Apple Events to *arbitrary* apps, which the sandbox forbids (E2). Under `#if MAS`, return false and rely on `NSRunningApplication.activate`. (b) The macOS 13 `CGWindowListCreateImage` path is obsoleted in macOS 15 (E15). Consider raising the MAS minimum to macOS 14 to drop it and remove a 2.4.5(viii) risk. (c) Test SCK capture of *other apps' windows* in a sandboxed build (E14 is unverified). |
| `macOS AutoClicker/Engine/ClickExecutor.swift` | `hasAccessibilityPermission` uses `AXIsProcessTrusted()`. Under the sandbox, full Accessibility is not available (E5). Under `#if MAS`, use `CGPreflightPostEventAccess()` / `CGRequestPostEventAccess()` only (E4). Note the existing comment that preflight can lag a fresh grant until relaunch, and keep the relaunch button. |
| `macOS AutoClicker/UI/PermissionOnboardingSheet.swift` | In MAS: (1) Drive the second row from post-event access, not `AXIsProcessTrusted`. (2) Keep the bundle path display with Reveal and Copy (AGENTS.md rule). Settings still lists the app under Privacy & Security > Accessibility (E3). (3) Wording: say "Allow this app to control your mouse (System Settings > Privacy & Security > Accessibility)" and state the purpose. Avoid implying it uses accessibility features, given the E8 rejection text. (4) `relaunchApp` (opens its own bundle) and `x-apple.systempreferences:` links: test these under the sandbox, behavior UNVERIFIED. |
| `macOS AutoClicker/UI/SettingsView.swift` | Same System Settings deep-link test. Add a privacy policy link here or in About (5.1.1, E20). |
| `macOS AutoClicker/App/AppPersistence.swift` | No path code change. `FileManager.urls(.applicationSupportDirectory)` returns the container path when sandboxed (E2). UI-test isolation still works. |
| `container-migration.plist` (new, MAS target) | `Move` → `${ApplicationSupport}/macOS-autoclicker`. This brings existing users' projects and logs into the container on first sandboxed launch (E28). It only matters if Developer ID users switch to the MAS build. |
| `macOS AutoClicker/Models/Project.swift` (`importFrom(folder:)`, `importFrom(timelineFile:)`, `loadActionScreenshot`) | Legacy timelines store **absolute** `screenshot_path` values outside the folder the user picked. The sandbox can't read them, so the copy is silently skipped (`try?`). Fix: when absolute sources are missing or unreadable, show an `NSOpenPanel` asking for the folder that contains them, which grants access (E29), then copy. `loadActionScreenshot`'s absolute branch then becomes dead in MAS. No bookmarks are needed once everything is copied into the container. |
| `macOS AutoClicker/App/AppState.swift` (`importProject`, `exportProject`) | `NSOpenPanel`/`NSSavePanel` work with user-selected read-write (E29). For export, if `exportTo(folder:)` creates a directory *at* the save-panel URL, check that writing children works in a sandboxed build (expected yes, UNVERIFIED). `activateFileViewerSelecting` is expected to work (UNVERIFIED). |
| `README.md` / `docs/permissions-and-signing.md` | Correct the "not on the Mac App Store" claim, and document both flavors in the same change. |
| Launch at login / auto-start | None present (grep found no SMAppService). Keep it that way, or add it only with an opt-in toggle (2.4.5(iii)). |

**Two flavors? Yes.** Ship the Developer ID flavor (current entitlements, full iPhone Mirroring AppleScript, own licensing or payment allowed) and the MAS flavor (sandbox, the `MAS` compile flag, IAP only), from one target with two build configurations and two entitlements files. A second target is not needed. Mixing a MAS build and a Developer ID build on one test Mac triggers container and TCC re-prompts (E30).

## 4. Submission checklist

1. Run a sandboxed spike first, before any metadata work. Build `Release-MAS`, then grant Screen Recording and Accessibility (post event). Verify each of these: capture of another app's window, display capture, click, drag, scroll, global hotkey, import with legacy absolute paths, export. Confirm with Activity Monitor's Sandbox column, or `codesign -d --entitlements - <app>` showing `app-sandbox` true.
2. Agreements: the Account Holder accepts the **Paid Apps Agreement** and completes tax and banking in App Store Connect > Business (E26). Enroll in the **Small Business Program** (E27).
3. Certificates: **Apple Distribution** (signs the app) and **Mac Installer Distribution** (signs the .pkg) (E31). Xcode automatic signing can create both, plus a Mac App Store provisioning profile for `com.fastsoftware.mac-autoclicker`. For the direct channel: **Developer ID Application** plus notarization (E33).
4. App record: the existing record for the bundle ID. Set the primary category to Utilities (`LSApplicationCategoryType` is already `public.app-category.utilities`). Choose a secondary category, for example Productivity, at your discretion.
5. Icon: verify the asset catalog supplies all macOS sizes including 1024 px (`icon_512x512@2x.png`) (E32). Run Xcode's archive validation.
6. Info.plist: `ITSAppUsesNonExemptEncryption` = NO. Bump `CFBundleShortVersionString` (0.1 → 1.0) and `CFBundleVersion`.
7. Add `PrivacyInfo.xcprivacy` to the target. In App Store Connect, set App Privacy to **Data Not Collected** (E19).
8. Privacy policy URL (required, E20), also linked inside the app. Support URL with real contact info (required, E25). A one-page static site on fastsoftware.uk is enough.
9. Age rating: complete the questionnaire. Expect the lowest tier, since there is no user-generated content, web or gambling. The exact tier labels are UNVERIFIED (Apple revised the ratings in 2025).
10. Screenshots: 1 to 10 PNGs at **2880x1800** (or 2560x1600, 1440x900, 1280x800), 16:10, no alpha (E24). Show the timeline editor, OCR match, region picker, and the permission onboarding.
11. Description: say what it automates and that all processing is local. Do not use the word "bot" for games (cheating implications, UNVERIFIED as a rejection cause). State the APIs' purpose (2.5.1 asks apps to "indicate that integration in their app description").
12. Review notes (max 4000 bytes, E25). Include:
    - What it does, in one line.
    - Why each permission is needed: Screen Recording to compare the target window against user-captured reference images; the Accessibility "post events" permission only to post mouse clicks and drags the user configured.
    - That no data leaves the device.
    - That it uses no AX element inspection or System Events (MAS flavor).
    - A demo project bundled or importable, with steps: open TextEdit, run the demo project, watch the clicks.
    - Where the visible indicator is while capturing (2.5.14, E21): the running state in the UI and menu bar.
    Attach a short screen recording if possible.
13. Archive with the MAS scheme. Organizer > Distribute App > App Store Connect > Upload. Then the build goes to TestFlight (Mac), internal testing, and Submit.
14. If rejected under 2.4.5 "Accessibility for non-accessibility purposes": reply in Resolution Center and cite that `CGEvent.post` uses the PostEvent TCC service, not the AX API (E3). If that fails, appeal to the App Review Board. If that also fails, ship Developer ID only.

## 5. Pricing / business recommendation

- **Models available on MAS:** paid upfront, free plus a non-consumable IAP unlock ("Pro"), or a subscription (all through StoreKit 2; license keys are banned, 3.1.1, E22). Competitors use all three (E16): RapidClick $2.99 upfront, Auto Macro $0.99 IAP, Tap Bot and Auto Clicker Manager weekly or monthly subscriptions plus lifetime options.
- **Recommendation:** a **free download with a one-time non-consumable "Pro" IAP**. Free tier: one project and basic clicks. Pro: OCR or image matching, unlimited projects, hotkeys. Rationale: reviewers and users can try it before granting two scary permissions, and OCR/SSIM matching sets it apart from the plain-interval clickers on the store. A subscription is hard to justify for a local tool with no server costs (opinion, not a sourced fact).
- **Commission:** 15% under the Small Business Program (E27).
- **Also sell direct (Developer ID plus notarization):** this channel keeps the full feature set, including iPhone Mirroring AppleScript and real Accessibility, and allows license keys and your own updater (Sparkle is outside MAS rules, but fine here). Merchant-of-record vendors (Paddle, Lemon Squeezy, Gumroad) handle VAT. Their fees are UNVERIFIED (E34).
- **Doing both:** keep prices the same and say in the MAS description that it is the sandboxed edition. Don't link to the external store from inside the MAS build (3.1.1 / 3.1.3 anti-steering risk; the exact current rule is UNVERIFIED for the US storefront after the 2025 changes).

| Channel | Pros | Cons |
|---------|------|------|
| MAS | Discovery, trust, Apple handles payment, tax and refunds | 15% commission; sandbox (no iPhone Mirroring scripting); App Review risk (E7/E8); updates must go through review |
| Developer ID direct | Full features, keep ~all revenue minus vendor fee, no review | You handle marketing, notarization, updater and licensing; Gatekeeper friction on first launch |

## 6. Open risks

1. **App Review 2.4.5 "Accessibility misuse" rejection** (E7, E8), despite DTS saying PostEvent is separate (E3). It is reviewer-dependent. The mitigation is clear review notes and an appeal.
2. **Sandboxed ScreenCaptureKit capture of other apps' windows is unconfirmed by Apple** (E14). Spike it first (checklist step 1).
3. **The iPhone Mirroring preset degrades in MAS.** The System Events scripting is out (E9, E10, E11). The keyboard-shortcut replacement is UNVERIFIED. iPhone Mirroring is also a niche, Apple-controlled app that may change.
4. **Game-cheating perception.** Autoclickers marketed for games may draw 5.x / 1.x scrutiny. UNVERIFIED: no primary-source rejection found. Keep marketing around productivity and accessibility of repetitive tasks.
5. **2.4.5(viii) deprecated APIs.** The macOS 13 `CGWindowListCreateImage` fallback is obsoleted in the macOS 15 SDK (E15). A minimum of macOS 14 for the MAS build removes it.
6. **2.5.14 indicator.** The app must clearly show when it is capturing the screen (E21).
7. **Legacy import regression** in the sandbox: absolute screenshot paths are silently skipped (Project.swift `try?`).
8. **TCC friction:** grants are tied to the signature. MAS and Developer ID builds don't share grants (E30). Users of both must grant twice.

## 7. Implemented (2026-12-11) and sandbox test evidence

### What exists now

| Item | Where |
|---|---|
| `Release-MAS` configuration (project, app, unit tests, UI tests) and scheme `macOS AutoClicker (MAS)` | `project.pbxproj`, `xcshareddata/xcschemes/` |
| App target settings in `Release-MAS`: entitlements `MacOSAutoClicker-MAS.entitlements` (sandbox + user-selected read/write, nothing else), `SWIFT_ACTIVE_COMPILATION_CONDITIONS = MAS`, `DEVELOPMENT_TEAM = H3425WJ3TM`, automatic signing, `MACOSX_DEPLOYMENT_TARGET = 14.0`, hardened runtime, `PRODUCT_NAME = "OCR AutoClicker"` (bundle `OCR AutoClicker.app`; `PRODUCT_MODULE_NAME` stays `macOS_AutoClicker`; bundle id unchanged). Debug and Release keep the old product name. | `project.pbxproj` |
| Version 1.0 from `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in every configuration | `Info.plist` |
| `PrivacyInfo.xcprivacy` (no tracking, no collected data, UserDefaults `CA92.1`) in the app resources | `App/` |
| `NSAppleEventsUsageDescription` removed from the MAS bundle by a build phase that runs after `Info.plist` processing, only when `CONFIGURATION == Release-MAS` | build phase "Strip Apple Events usage key (MAS)" |
| `#if MAS`: no AppleScript / System Events code, no `AEDeterminePermissionToAutomateTarget`, no AX raise, no `CGWindowListCreateImage`; permission check is `CGPreflightPostEventAccess`; onboarding row reads "Mouse Control" and has no Automation row (bundle path, Reveal in Finder, Copy Path and the + / ⌘⇧G steps stay) | `ScreenCapture`, `ClickExecutor`, `IPhoneMirroringController`, `AutomationEngine`, `PermissionOnboardingSheet` |
| `ActionType.isAvailableInThisBuild` / `availableCases`: open_app and close_app are unavailable in MAS; old files still decode and the engine skips such actions with a warning | `Models/ClickAction.swift` |
| Screen Recording guard: every capture entry point returns nil while `CGPreflightScreenCaptureAccess()` is false; `listWindows` uses the non-prompting CGWindowList path then; `CGRequestScreenCaptureAccess()` is called only by the onboarding button; `ScreenCapture.blockedWithoutPermission` counts skipped calls | `Engine/ScreenCapture.swift` |
| `scripts/appstore/mas-build-check.sh` prints `MAS_BUILD_OK` after checking sandbox true, no apple-events entitlement, no temporary exception, no Apple Events usage key, minimum macOS 14.0, version 1.0, bundled privacy manifest, and no AppleScript symbols in the binary | `scripts/appstore/` |

Not done: `container-migration.plist`, the legacy absolute-path import prompt, the privacy-policy link, and the keyboard-shortcut replacement for the iPhone Mirroring menu commands. The document's earlier rows for them still apply.

### Build check

`MAS_BUILD_OK` for `OCR AutoClicker.app` (ad-hoc signed; `CFBundleName` and `CFBundleDisplayName` read back as "OCR AutoClicker"; `get-task-allow` is added by ad-hoc signing and is absent from a distribution signature).

### Unit tests

`Executed 92 tests, with 1 test skipped and 0 failures`, `XCTEST_EXIT=0`, both for the standard build and for `SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG MAS'`. The skip is the in-process E2E that needs Screen Recording inside XCTest. New: `MasFlavorTests` (build-flavor behavior) and `ScreenCaptureGuardTests` (no capture backend is invoked when the probe says no).

### Sandbox E2E (risk 2 above: is capture of another app's window possible in the sandbox?)

Method: the app's own `ScreenCapture`, `ClickExecutor`, `AutomationEngine` and `ClickGuard` sources, compiled with `-D MAS`, packaged as a minimal `.app` (own bundle id), ad-hoc signed with `MacOSAutoClicker-MAS.entitlements`, and launched directly from the shell (so TCC responsibility stays with the shell that already holds the grants; the question is what the sandbox blocks). A separate unsandboxed host process owns the windows and counts the clicks it really receives. Three variants: standard build unsandboxed (control), MAS code unsandboxed (negative control for the proof), MAS code sandboxed.

Sandbox proof (sandboxed run): `NSHomeDirectory() = ~/Library/Containers/<driver bundle id>/Data`, `APP_SANDBOX_CONTAINER_ID` set, listing the real home directory and writing a file in it both denied, `codesign` shows `app-sandbox` true. The unsandboxed MAS-code run shows the real home, no container id, and both operations allowed.

Result `MAS_E2E_OK`, identical in all three variants:
- (a) ScreenCaptureKit captured the other process's window (720x240 px for a 360x120 pt window, mean RGB (49,209,89) = the host's green) and a region capture.
- (b) The engine fired 14 interval clicks plus 4 (stopAfterFires=4, finished `completed`) and one direct `ClickExecutor` click; the host received 19 clicks, exactly 14 + 4 + 1.
- The sandbox did not block capture or posted clicks. Both TCC permissions were granted to the shell: screen recording and post-event were true inside the sandbox.

### Activation (c): NOT confirmed, limited in the sandbox

Nine runs (3 per variant), cover window above the target, `ScreenCapture.bringToFront` (MAS: `NSRunningApplication.activate` only):

| Variant | `bringToFront` returned | host became frontmost app | target window on top | clicks on target after the engine ran |
|---|---|---|---|---|
| standard, unsandboxed (AX raise available) | true x3 | yes x3 | yes x3 | 10 each |
| MAS code, unsandboxed | true x3 | yes x3 | no x3 | 0 (skipped with a warning) |
| MAS code, sandboxed | false x3 | no x3 | no x3 | 0 (skipped with a warning) |

So in the sandbox, `NSRunningApplication.activate` did not bring a separate process's app forward from this launch context, while the same code unsandboxed did. Reasons not measured: macOS 14 cooperative activation, a missing user-activation event for the launching process, or sandbox policy. Consequence: if the target window is covered by another app, the MAS build skips the click and logs the existing "Click skipped ... Bring the target window to the front" warning; it never clicks the wrong window. The user must raise the target window themselves. This was tested with an accessory-app borderless host; a regular app launched by the user may behave differently (UNVERIFIED).

### Screen Recording prompt measurement

Counting `showing the prompt for com.fastsoftware.mac-autoclicker` lines (tccd, subsystem `com.apple.TCC`) across one run of the UI smoke suite: 13 lines on the old code (13 tests), 16 lines on the fixed code (16 tests). The count tracks app launches, not capture: each is a `TCCAccessLaunchDisclosurePromptIfNeeded` request from the launching process, so the guard does not change it. What the guard did change: Screen Recording requests with `preflight=no` (the ones that can show the capture dialog) went from 13 to 0 in the same suites; the remaining 33 are `preflight=yes` checks, which never prompt. Whether the launch-disclosure line produces a visible dialog is UNVERIFIED.
