# Project context

Native Swift/SwiftUI macOS OCR autoclicker, targeting macOS 13+. The shared Xcode
scheme is `macOS AutoClicker`. See `README.md` for architecture and features.

## Requirements carried forward

- Permission onboarding must prominently show the running app's bundle path,
  with Reveal in Finder and Copy Path buttons. Include the manual Accessibility
  add steps: click +, press Command-Shift-G, and paste that path. Preserve the
  live permission-status polling. See `docs/permissions-and-signing.md`.
- Keep projects, screenshots, OCR, and matching local. The app has no network
  features; `KeyboardShortcuts` is its only third-party dependency.
- Route project/log paths and onboarding preferences through `AppPersistence`.
  UI-test resets must only touch isolated test storage. Older revisions reset
  the real Application Support directory, so back up user data before testing
  those revisions. See `docs/testing.md`.

## Validation

Run persistence tests without launching the app:

```bash
xcodebuild -project "macOS AutoClicker.xcodeproj" -scheme "macOS AutoClicker" \
  -destination 'platform=macOS' -only-testing:'macOS AutoClickerTests' test
```

Omit `-only-testing` to include the UI suites. UI tests operate the desktop and
need the app unobstructed; macOS may also require interactive authorization.
If the configured signing certificate is missing, append
`CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` for local validation. Keep the saved
signing settings intact so a stable development identity can preserve TCC grants.
