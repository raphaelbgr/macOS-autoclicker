#!/usr/bin/env bash
# archive-upload.sh: archive the Mac App Store scheme, export, and upload to App Store Connect.
#
#   scripts/appstore/archive-upload.sh                 # archive + export + upload, then wait for processing
#   BUILD=7 scripts/appstore/archive-upload.sh         # force the build number (CFBundleVersion)
#   EXPORT_ONLY=1 scripts/appstore/archive-upload.sh   # archive + export a local .pkg, no upload
#   DRY_RUN=1 scripts/appstore/archive-upload.sh       # print the plan and the commands, run nothing
#
# Build number: CURRENT_PROJECT_VERSION is passed on the xcodebuild command line (the project's
# Info.plist has CFBundleVersion = $(CURRENT_PROJECT_VERSION)); the pbxproj is never edited.
# Default = highest build already in App Store Connect + 1 (asc.py next-build-number).
#
# Signing: cloud-managed, via -allowProvisioningUpdates plus the App Store Connect API key
# (no Mac Installer Distribution certificate is needed locally). Fallback: docs/appstore/README.md.
#
# Credentials: ASC_KEY_ID / ASC_ISSUER_ID from env or ~/.appstoreconnect/macos-autoclicker.env.
# The .p8 stays in ~/.appstoreconnect/private_keys/; only its path is passed to xcodebuild.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
cd "$ROOT"

PROJECT="macOS AutoClicker.xcodeproj"
SCHEME="macOS AutoClicker (MAS)"
CONFIGURATION="Release-MAS"
TEAM_ID="${TEAM_ID:-H3425WJ3TM}"
BUILD_ROOT="${BUILD_ROOT:-$HOME/mnt/macos-autoclicker-build}"   # APFS image; the SMB share fails codesign
ARCHIVES="$BUILD_ROOT/archives"
DD="$BUILD_ROOT/DerivedData-mas"
ENV_FILE="${ASC_ENV_FILE:-$HOME/.appstoreconnect/macos-autoclicker.env}"
DRY_RUN="${DRY_RUN:-0}"
EXPORT_ONLY="${EXPORT_ONLY:-0}"

say() { printf '==> %s\n' "$*"; }
die() { printf 'ARCHIVE_FAIL %s\n' "$*"; exit 1; }
run() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '   DRY-RUN:'
    for a in "$@"; do a="${a//$KEY_ID/<key-id>}"; a="${a//$ISSUER/<issuer-id>}"; printf ' %q' "$a"; done
    printf '\n'
  else "$@"; fi
}

# ---- credentials (parsed as text, never sourced) --------------------------------------
envget() { [ -f "$ENV_FILE" ] && sed -n "s/^$1=//p" "$ENV_FILE" | head -1 | tr -d "\"'" || true; }
KEY_ID="${ASC_KEY_ID:-$(envget ASC_KEY_ID)}"
ISSUER="${ASC_ISSUER_ID:-$(envget ASC_ISSUER_ID)}"
[ -n "$KEY_ID" ] && [ -n "$ISSUER" ] || die "ASC_KEY_ID / ASC_ISSUER_ID not set (env or $ENV_FILE)"
KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8"
[ -f "$KEY_PATH" ] || die "API key file missing: $KEY_PATH"

# ---- preflight --------------------------------------------------------------------------
command -v xcodebuild >/dev/null || die "xcodebuild not found"
# Refuse to write a build onto the OS disk when the image is not attached (mkdir -p would).
mount | grep -q " on $BUILD_ROOT (" || die "$BUILD_ROOT is not a mounted volume. Attach it first: diskutil image attach --mountOptions nobrowse --mountPoint ~/mnt/macos-autoclicker-build /Volumes/fast-load/.shared-cache/mac-mini/macOS-autoclicker/macos-autoclicker-build.asif"
used=$(df -P "$BUILD_ROOT" | awk 'NR==2{gsub("%","",$5); print $5}')
[ "${used:-100}" -lt 95 ] || die "$BUILD_ROOT is ${used}% full"
xcodebuild -project "$PROJECT" -list 2>/dev/null | grep -qxF "        $SCHEME" || die "scheme '$SCHEME' not found in $PROJECT"

# ---- build number -----------------------------------------------------------------------
if [ -z "${BUILD:-}" ]; then
  out=$("$HERE/asc.sh" next-build-number 2>&1 | tail -1)
  case "$out" in
    "NEXT_BUILD "*) BUILD="${out#NEXT_BUILD }";;
    *) die "cannot read the latest build from App Store Connect ($out). Set BUILD=<n> explicitly.";;
  esac
fi
case "$BUILD" in ''|*[!0-9]*) die "BUILD must be a positive integer, got '$BUILD'";; esac
say "build number $BUILD, team $TEAM_ID, scheme '$SCHEME' ($CONFIGURATION)"

STAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="$ARCHIVES/OCR-AutoClicker-b$BUILD-$STAMP.xcarchive"
EXPORT_DIR="$ARCHIVES/export-b$BUILD-$STAMP"
PLIST="$ARCHIVES/ExportOptions-b$BUILD.plist"
LOG="$ARCHIVES/archive-b$BUILD-$STAMP.log"
AUTH=(-allowProvisioningUpdates -authenticationKeyPath "$KEY_PATH"
      -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER")
DEST=upload; [ "$EXPORT_ONLY" = 1 ] && DEST=export

if [ "$DRY_RUN" != 1 ]; then
  mkdir -p "$ARCHIVES"
  cat > "$PLIST" <<PLISTEOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>$DEST</string>
    <key>teamID</key><string>$TEAM_ID</string>
    <key>signingStyle</key><string>automatic</string>
    <key>uploadSymbols</key><true/>
    <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLISTEOF
  plutil -lint "$PLIST" >/dev/null || die "generated ExportOptions plist is invalid"
fi

# ---- archive ----------------------------------------------------------------------------
say "[1/3] archive -> $ARCHIVE"
if ! run xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIGURATION" \
      -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" -derivedDataPath "$DD" \
      "${AUTH[@]}" CURRENT_PROJECT_VERSION="$BUILD" DEVELOPMENT_TEAM="$TEAM_ID" archive \
      > >( [ "$DRY_RUN" = 1 ] && cat || tee "$LOG" >/dev/null ) 2>&1; then
  grep -E "error:" "$LOG" | head -10 || true; tail -30 "$LOG" || true
  die "archive failed (full log $LOG)"
fi

if [ "$DRY_RUN" != 1 ]; then
  APP=$(ls -d "$ARCHIVE"/Products/Applications/*.app | head -1)
  ent=$(codesign -d --entitlements :- "$APP" 2>/dev/null || true)
  printf '%s' "$ent" | grep -q "com.apple.security.app-sandbox" || die "archived app is not sandboxed (wrong scheme/entitlements?)"
  cfbv=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")
  [ "$cfbv" = "$BUILD" ] || die "archived CFBundleVersion is '$cfbv', expected '$BUILD' (does the project read CURRENT_PROJECT_VERSION?)"
  say "archive OK: sandboxed, CFBundleVersion=$cfbv"
fi

# ---- export (+ upload) ------------------------------------------------------------------
say "[2/3] export ($DEST) -> $EXPORT_DIR"
if ! run xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$PLIST" \
      -exportPath "$EXPORT_DIR" "${AUTH[@]}" \
      > >( [ "$DRY_RUN" = 1 ] && cat || tee -a "$LOG" >/dev/null ) 2>&1; then
  grep -E "error:" "$LOG" | tail -10 || true; tail -30 "$LOG" || true
  die "export failed (full log $LOG). If it complains about a Mac Installer Distribution certificate, see docs/appstore/README.md (fallback)"
fi
if [ "$DRY_RUN" = 1 ]; then echo "ARCHIVE_DRY_RUN build=$BUILD"; exit 0; fi
if [ "$EXPORT_ONLY" = 1 ]; then ls -l "$EXPORT_DIR"; echo "ARCHIVE_EXPORTED build=$BUILD dir=$EXPORT_DIR"; exit 0; fi

# ---- wait for processing ----------------------------------------------------------------
say "[3/3] waiting for App Store Connect to process build $BUILD (max 30 min)"
start=$SECONDS
while :; do
  out=$("$HERE/asc.sh" build-status "$BUILD" 2>&1 | tail -1 || true)
  case "$out" in
    BUILD_VALID*) echo "ARCHIVE_UPLOADED build=$BUILD ($out)"; exit 0;;
    BUILD_FAILED*) die "processing failed: $out";;
  esac
  [ $((SECONDS - start)) -lt 1800 ] || die "timed out waiting for build $BUILD (last: $out)"
  sleep 30
done
