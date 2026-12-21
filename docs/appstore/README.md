# Mac App Store release runbook (OCR AutoClicker)

Bundle id `com.fastsoftware.mac-autoclicker`, store name "OCR AutoClicker", team `H3425WJ3TM`, platform MAC_OS, primary language English (U.S.). Tools live in `scripts/appstore/`. Every command ends with one verdict line.

## Setup

| Item | Value |
|---|---|
| API key file | `~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8` (never in the repo; only `xcrun altool --generate-jwt` reads it) |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | env vars, else `KEY=VALUE` lines in `~/.appstoreconnect/macos-autoclicker.env` (mode 600, outside the repo; override the path with `ASC_ENV_FILE`) |
| `BUILD` / `BUILD_ROOT` / `TEAM_ID` / `DRY_RUN` / `EXPORT_ONLY` | optional, used by `archive-upload.sh` |
| `ASC_BUNDLE_ID`, `ASC_PLATFORM` | testing overrides, to run the read-only checks against another app |

Network calls from a sandboxed shell need the sandbox disabled for that command. Mutating commands accept `--dry-run` (reads happen, writes are only printed).

## Runbook

1. **Register the bundle id** (done 2026-12-10): `scripts/appstore/asc.sh register-bundle` prints `BUNDLE_OK <id>`. ASC reports a MAC_OS registration back as platform `UNIVERSAL`; the tool accepts that.
2. **Create the app record** (web step, operator): https://appstoreconnect.apple.com/apps. The API cannot do it: the Apps page says "Don't use this API to create new apps; instead, create new apps on the App Store Connect website." (https://developer.apple.com/documentation/appstoreconnectapi/apps; there is no `POST /v1/apps` page). Check with `asc.sh app-status` -> `APP_RECORD_OK <appId>`.
3. **Push metadata**: `asc.sh push-metadata metadata.json [--dry-run]` (schema below). Idempotent; unchanged fields are skipped.
4. **Upload screenshots**: `check-screenshots.sh <dir>` then `asc.sh upload-screenshots <dir>`. Replaces the en-US `APP_DESKTOP` set with the PNGs sorted by name. Optional video: `check-video.sh <dir>` (the API tool does not upload previews).
5. **Archive and upload**: `scripts/appstore/archive-upload.sh`. Waits until processing ends with `ARCHIVE_UPLOADED`. Check later with `asc.sh build-status`.
6. **Attach the build**: `asc.sh attach-build <build-number>` -> `BUILD_ATTACHED <n>`.
7. **Price** (operator choice): `asc.sh price-status` reads it (`PRICE_OK <price>`); `asc.sh set-price <usd> [--dry-run]` changes it. Other territories follow the USA base price automatically.
8. **Check, then submit**: `asc.sh metadata-status` must say `METADATA_OK`, `check-urls.sh` must say `URLS_OK`, then `asc.sh submit` (it refuses unless metadata is complete) -> `SUBMIT_OK`. Track with `asc.sh review-status`.

## Operator-only steps

- Accept the **Paid Apps Agreement** and finish tax and banking (App Store Connect > Business). The API cannot do it.
- Create the app record in the web UI (step 2).
- Choose the price (step 7).
- Answer the **App Privacy** questionnaire (Data Not Collected) in the web UI; the API does not expose it, so `metadata-status` only warns.
- Press submit (step 8) once you accept the metadata.

## Verdict lines

| Command | Verdicts |
|---|---|
| register-bundle | `BUNDLE_OK <id>` |
| app-status | `APP_RECORD_OK <appId>` / `APP_RECORD_MISSING <why>` |
| build-status [build-or-version] | `BUILD_VALID <version> (<build>)` / `BUILD_PROCESSING ...` / `BUILD_NONE` / `BUILD_FAILED ...` |
| metadata-status | `METADATA_OK` / `METADATA_MISSING <list>`; `WARN` lines above it are extra blockers seen on the tvOS app (copyright, content rights, availability) and are not part of the verdict |
| review-status | `SUBMITTED <state>` / `NOT_SUBMITTED <state>` |
| price-status | `PRICE_OK <customerPrice>` / `PRICE_MISSING <why>` |
| push-metadata | `PUSH_OK` / `PUSH_FAIL` / `PUSH_DRY_RUN` |
| upload-screenshots | `SCREENSHOTS_OK <n>` / `SCREENSHOTS_FAIL ...` |
| set-price, attach-build, submit | `PRICE_OK`, `BUILD_ATTACHED`, `SUBMIT_OK`, or the matching `_FAIL` / `_DRY_RUN` |

`metadata-status` required items: en-US version localization (description, keywords, supportUrl), appInfo en-US localization (name, subtitle, privacyPolicyUrl), primary category, complete age-rating declaration (the optional fields `kidsAgeBand`, the three override fields, `gracRatingClassificationNumber`, `developerAgeRatingInfoUrl` may stay empty; an older record such as the tvOS app shows empty newer questions), review detail (first and last name, email, phone, notes), at least one `APP_DESKTOP` screenshot, an attached build, and a price schedule that holds a price. `promotionalText` is optional.

## metadata.json schema

Unknown keys are rejected before any request is sent. The lead writes the real file; this repo contains none.

```json
{
  "versionString": "1.0",
  "copyright": "2026 Fast Software",
  "releaseType": "MANUAL",
  "usesIdfa": false,
  "contentRightsDeclaration": "DOES_NOT_USE_THIRD_PARTY_CONTENT",
  "primaryCategory": "UTILITIES",
  "secondaryCategory": "PRODUCTIVITY",
  "localizations": {
    "en-US": {
      "name": "OCR AutoClicker",
      "subtitle": "...",
      "privacyPolicyUrl": "https://...",
      "description": "...",
      "keywords": "a,b,c",
      "supportUrl": "https://...",
      "promotionalText": "...",
      "marketingUrl": "https://...",
      "whatsNew": "..."
    }
  },
  "ageRating": { "preset": "all-none", "gambling": false },
  "reviewDetail": {
    "contactFirstName": "...", "contactLastName": "...", "contactEmail": "...",
    "contactPhone": "+55...", "notes": "...", "demoAccountRequired": false
  }
}
```

- Required: `versionString`, and `localizations.en-US` with `name`, `subtitle`, `privacyPolicyUrl`, `description`, `keywords`, `supportUrl`. Everything else is optional. Fields of a localization are routed automatically to the appInfo localization (`name`, `subtitle`, `privacyPolicyUrl`, `privacyPolicyText`, `privacyChoicesUrl`) or the version localization (`description`, `keywords`, `promotionalText`, `supportUrl`, `marketingUrl`, `whatsNew`).
- `releaseType`: `MANUAL`, `AFTER_APPROVAL` or `SCHEDULED`. Category ids come from `GET /v1/appCategories?filter[platforms]=MAC_OS`; an unknown id fails with the valid list.
- `ageRating`: attribute names as in the API's AgeRatingDeclaration (booleans, and `NONE | INFREQUENT_OR_MILD | FREQUENT_OR_INTENSE | INFREQUENT | FREQUENT` for the content questions). `"preset": "all-none"` first fills every content question with `NONE` and every yes/no question with `false`; explicit keys then override it.
- `reviewDetail.notes` is limited to 4000 bytes (checked locally).
- If an editable version with another version string exists, it is renamed to `versionString`; a version that is already in review or live is never touched.

## Build and upload notes

- `archive-upload.sh` archives scheme `macOS AutoClicker (MAS)`, configuration `Release-MAS`, into `~/mnt/macos-autoclicker-build/archives/` (the APFS image; the script refuses to run if it is not mounted, and never writes to `~/Library`). `DerivedData-mas` lives there too.
- The build number is the highest existing ASC build + 1 (`asc.sh next-build-number`), passed as `CURRENT_PROJECT_VERSION=<n>` on the command line; the project's Info.plist already reads `CFBundleVersion = $(CURRENT_PROJECT_VERSION)`. The script checks the archived `CFBundleVersion` and that the entitlements contain `app-sandbox`.
- `DEVELOPMENT_TEAM=$TEAM_ID` (default `H3425WJ3TM`, the team that owns the app record) is also passed on the command line. The app target's Debug and Release-MAS settings carry the same team.
- Export options: `method app-store-connect`, `destination upload`, `teamID`, `signingStyle automatic`, `manageAppVersionAndBuildNumber false` (all keys listed by `xcodebuild -help`). `EXPORT_ONLY=1` exports a local package instead of uploading.
- Signing is cloud-managed through `-allowProvisioningUpdates` with the API key. **Fallback** if export fails for lack of a "Mac Installer Distribution" certificate: create the certificate through the API with a CSR. 1) `openssl req -new -newkey rsa:2048 -nodes -keyout installer.key -out installer.csr -subj "/CN=OCR AutoClicker Installer"`. 2) `POST /v1/certificates` with `certificateType` `MAC_INSTALLER_DISTRIBUTION` and the CSR text as `csrContent` (verify the field names on https://developer.apple.com/documentation/appstoreconnectapi/post-v1-certificates first). 3) Download the returned `certificateContent` (base64 DER), convert it to PEM, bundle it with the key into a .p12 and import that into a keychain xcodebuild can use. Keep the key and .p12 outside the repo.

## Site and URLs

`docs/site/` holds index, support and privacy pages (one shared CSS, light and dark). `urls.env` points to `https://raphaelbgr.github.io/macOS-autoclicker/support.html` and `.../privacy.html`, and `check-urls.sh` fails until those are live. Publishing: GitHub Pages serves the `gh-pages` branch root, which holds a copy of `docs/site/` plus an empty `.nojekyll`. After editing `docs/site/`, copy the four files into a `gh-pages` checkout, commit, push, then run `check-urls.sh`. Pages use relative links only.
