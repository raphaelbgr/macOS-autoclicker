#!/bin/bash
# Builds the Mac App Store edition (Release-MAS, ad-hoc signed) and checks the
# result: sandbox entitlement present, no Apple Events entitlement, no Apple
# Events usage key, minimum macOS 14.0, version 1.0, privacy manifest bundled,
# and no AppleScript symbols in the binary.
#
# Usage: scripts/appstore/mas-build-check.sh
# Env:   MAS_BUILD_DIR  where DerivedData-mas and SourcePackages live
#                       (default: <repo>/build/mas). Keep it off a small OS disk.
# Prints MAS_BUILD_OK, or MAS_BUILD_FAIL <reason> (exit 1).
set -u
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${MAS_BUILD_DIR:-$REPO/build/mas}"
DD="$OUT/DerivedData-mas"
PKG="$OUT/SourcePackages"
LOG="$OUT/mas-build.log"
mkdir -p "$OUT"

fail() { echo "MAS_BUILD_FAIL $1"; exit 1; }

cd "$REPO" || fail "cannot cd to repo"
# Ad-hoc signing with no profile so the build needs no developer account.
xcodebuild -project "macOS AutoClicker.xcodeproj" -scheme "macOS AutoClicker (MAS)" \
  -configuration Release-MAS -destination 'platform=macOS' \
  -derivedDataPath "$DD" -clonedSourcePackagesDirPath "$PKG" \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER= \
  build > "$LOG" 2>&1 || fail "xcodebuild failed (see $LOG)"

APP="$DD/Build/Products/Release-MAS/OCR AutoClicker.app"
[ -d "$APP" ] || fail "app bundle not found: $APP"
PLIST="$APP/Contents/Info.plist"
BIN="$APP/Contents/MacOS/OCR AutoClicker"

ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
[ -n "$ENT" ] || fail "codesign shows no entitlements"
echo "$ENT" | tr -d '\n' | grep -q '<key>com.apple.security.app-sandbox</key><true/>' \
  || fail "app-sandbox entitlement is not true"
echo "$ENT" | grep -q 'apple-events' && fail "entitlements contain apple-events"
echo "$ENT" | grep -q 'temporary-exception' && fail "entitlements contain a temporary exception"

/usr/libexec/PlistBuddy -c "Print :NSAppleEventsUsageDescription" "$PLIST" >/dev/null 2>&1 \
  && fail "Info.plist still has NSAppleEventsUsageDescription"
[ "$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$PLIST" 2>/dev/null)" = "14.0" ] \
  || fail "LSMinimumSystemVersion is not 14.0"
[ "$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST" 2>/dev/null)" = "1.0" ] \
  || fail "CFBundleShortVersionString is not 1.0"
[ -n "$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST" 2>/dev/null)" ] \
  || fail "CFBundleVersion is empty"
[ -f "$APP/Contents/Resources/PrivacyInfo.xcprivacy" ] || fail "PrivacyInfo.xcprivacy missing from the bundle"

if nm -u "$BIN" 2>/dev/null | grep -qi -E 'AEDeterminePermission'; then fail "binary imports AEDeterminePermissionToAutomateTarget"; fi
if strings "$BIN" | grep -q -E 'NSAppleScript|System Events|com\.apple\.systemevents'; then fail "binary contains AppleScript / System Events strings"; fi

echo "app:       $APP"
echo "sandbox:   true; apple-events entitlement: none; Apple Events usage key: none"
echo "name:      $(/usr/libexec/PlistBuddy -c "Print :CFBundleName" "$PLIST") / $(/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$PLIST")"
echo "version:   1.0 ($(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")); LSMinimumSystemVersion 14.0"
echo "privacy:   PrivacyInfo.xcprivacy bundled; no AppleScript symbols"
echo "MAS_BUILD_OK"
