# UI testing — running the XCUITest suites

Target `macOS AutoClickerUITests`, shared scheme `macOS AutoClicker`. Two suites, 32 tests (a third, `ScreenshotTourTests`, captures screenshots and asserts nothing):

- **`AutoClickerUITests`** — 16 smoke tests, including the Help window tests: launch/window, isolated project/log
  storage, onboarding Skip flow, sidebar selection, target picker options,
  Add-Action sheet fields, Start/Stop.
- **`ActionEditorCombinationTests`** — 16 tests asserting the editor's conditional UI
  over the trigger × action matrix (recognition vs after-trigger; every gesture's
  special fields; Open/Close-app sections; the phone-only warning).

## Run

```bash
xcodebuild -project "macOS AutoClicker.xcodeproj" -scheme "macOS AutoClicker" \
  -destination 'platform=macOS' test
```

The `macOS AutoClickerTests` target holds the persistence, engine, model and picker-session
regression tests (`PickerSessionTests`: needs-picking rules, stream error `-3815`, region crop
and resize pixel math). These run without launching the app or requiring UI-automation authorization:

```bash
xcodebuild -project "macOS AutoClicker.xcodeproj" -scheme "macOS AutoClicker" \
  -destination 'platform=macOS' -only-testing:'macOS AutoClickerTests' test
```

If the configured Apple Development certificate is unavailable, append
`CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` for local ad-hoc signing. These builds
may require re-authorizing Accessibility for manual use;
use a stable development identity when working with that permission.
For command-line runs without an Xcode account (no provisioning), sign with the
stable identity explicitly: `CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Apple Development"
DEVELOPMENT_TEAM=H3425WJ3TM PROVISIONING_PROFILE_SPECIFIER=`. The designated requirement
then stays the same across rebuilds, so one Accessibility grant covers every test launch.

## Help window tests and screenshots

- `AutoClickerUITests.testHelpWindowOpensFromMenuAndShowsGuides` opens Help from the
  Help menu, checks the menu lists Contact Support…, selects every guide, and asserts
  its title, its first step, each image it should show (drawn at a real size, so a
  missing asset fails) and the support address footer.
- `AutoClickerUITests.testContextualHelpButtonsOpenHelpAtTheRightGuide` clicks the **?**
  buttons in the header and in the action editor.
- `AutoClickerUITests.testDemoSeedCreatesSampleProject` checks the `-uitest-seed demo` project.
- `ScreenshotTourTests.testHelpImagesLight` / `testHelpImagesDark` capture the Help
  images from the demo project (never pressing Start or Capture Now). The runner is
  sandboxed, so export them from the result bundle:
  `xcrun xcresulttool export attachments --path <bundle>.xcresult --output-path <dir>`,
  then add each pair to `Resources/Assets.xcassets/help-<topic>-<n>.imageset` as a
  light and a dark (luminosity) variant.
- `scripts/check-tooltips.py` (and `--self-test`) is the tooltip gate, see the README.

## The automation-mode gate (read this when the run fails)

macOS gates UI-test automation behind an **interactive authorization**
(`testmanagerd` requires Touch ID / password to enable automation mode). It
**re-locks periodically** (observed: daily). Symptom:

```
Failed to initialize for UI testing: … Timed out while enabling automation mode.
```

Fix: run the tests once from Xcode (**⌘U**) and authenticate the dialog; CLI runs
then work until the next re-lock. No headless workaround exists.

## Launch-argument hooks (app side)

| Argument | Effect |
|---|---|
| `-uitest-reset` | Clears this test's temporary projects/logs and resets its onboarding preference |
| `-uitest-skip-onboarding` | Marks onboarding as completed (suppresses the overlay) |
| `-uitest-onboarding-test` | Reset + force the onboarding overlay to show (used by the onboarding test) |
| `-uitest-fake-picker` | DEBUG builds only. The system picker cannot be driven by XCUITest, so **Choose Window…** / **Choose Display…** return a fake window ("Fake Target App", id 90001) or the main display at once, and Capture Now / the live preview read a drawn fixture image instead of a stream. Compiled out of release builds (`PickerCapture.fakeEnabled`). Place it before `-ApplePersistenceIgnoreState YES` to keep the token count even |
| `-uitest-seed demo` | Creates the sample project "Daily routine" (five actions covering every trigger type, generated reference pictures, a Region target, match scores and activity-log lines) plus two empty projects. Used by the Help tests and the Help screenshots. Seeding code: `App/DemoSeed.swift` |

The `-uitest-seed demo` pair counts as two arguments. NSUserDefaults reads `-key value`
pairs, so keep the number of tokens after `-ApplePersistenceIgnoreState YES` even
(add `-AppleInterfaceStyle Dark` as another pair for a Dark run).
| `-ApplePersistenceIgnoreState YES` | Skips macOS window-state restoration — without it the SwiftUI window can fail to appear under XCUITest |

## Isolated storage

Any `-uitest*` launch argument selects test storage before projects are loaded or
logs are opened. `UITestSupport` assigns a fresh UUID to
`MACOS_AUTOCLICKER_UITEST_ID` for each test and shares the runner's temporary
directory via `MACOS_AUTOCLICKER_UITEST_TEMP_DIRECTORY`. This keeps the app and
runner on the same store even when macOS gives them different temporary
directories. The app uses:

- Files: `<temporary directory>/macOS-autoclicker-uitests/<UUID>/`, containing
  `projects/` and `logs/`.
- Onboarding preferences: `com.fastsoftware.mac-autoclicker.uitests.<UUID>`.

The UUID stays the same across app relaunches within a test. Teardown terminates
the app, deletes that test's temporary directory, and removes its preferences
suite. An interrupted runner can leave temporary data behind. Missing or invalid
UUIDs get a fresh isolated store on each launch. The environment variable alone
has no effect on normal launches.

`AppPersistenceTests` checks reset isolation, separate test sessions, normal
storage paths, differing process temporary directories, malformed/missing IDs,
onboarding precedence, and preservation of
window preferences. The UI smoke suite also checks that the running app actually
writes its seeded project and logs into the test store.

## Hard-learned constraints

1. **Older builds delete the real user project store with `-uitest-reset`.**
   Rebuild after pulling the isolation fix before using `test-without-building`.
   If testing an older revision, back up
   `~/Library/Application Support/macOS-autoclicker/` first.
2. **Window restoration:** the original all-6-failures run traced to macOS
   restoring zero windows after XCUITest's SIGKILL relaunch cycle; the fix is the
   `-ApplePersistenceIgnoreState YES` argument plus the reset clearing
   only app keys (never `removePersistentDomain`, which nukes the NSWindow
   restoration keys SwiftUI needs).
3. **Permission gate ≠ automation gate.** The app's Accessibility permission
   and the test runner's automation-mode authorization are independent;
   the 2-second permission-gate poll is suppressed under any `-uitest*` argument so
   tests stay deterministic.
4. A connected iPhone can spam `xcodebuild` output with unrelated
   `DTDKRemoteDeviceConnection` errors — filter with
   `grep -Ev "DTDK|iPhoneConnect|Developer Disk Image"`; they are not failures.
