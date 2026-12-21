#!/bin/bash
# make-visuals.sh [APP_SRC]
# Rebuilds the app + demo target + helper tools, runs the app for real against "Demo Desk",
# captures raw Retina window shots, records the demo video and composites the App Store screenshots.
#   APP_SRC   directory holding "macOS AutoClicker.xcodeproj" (default: this repository)
# Environment:
#   MK_WORK       scratch dir (default ~/mnt/macos-autoclicker-build/qa/marketing)
#   MK_HAVE_LOCK  set to 1 when the caller already holds ~/mnt/macos-autoclicker-build/desktop.lock
#   MK_SKIP_BUILD set to 1 to reuse the existing app build
#   MK_STEPS      comma list of live stages to run: shots,video,light,onboarding (default all)
#   MK_NO_COMPOSE set to 1 to stop after the live captures and encoding (no compositing)
#   MK_APP_BIN / MK_STORE_TMP  run this exact app binary (skips the build) / isolated-storage root it can read
#   MK_MAS_UI     with MK_FLAVOR=dev: compile the Debug build with the MAS flag so it shows the store edition UI
#   MK_VIDEO_SECS seconds the automation runs during the recorded take (default 24; video is about that + 4 s)
# Prints: VISUALS_OK shots=<n> video=<path> seconds=<n>
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
APP_SRC="${1:-$REPO}"
B="$HOME/mnt/macos-autoclicker-build"
W="${MK_WORK:-$B/qa/marketing}"
OUT="$REPO/docs/appstore"
SECS="${MK_VIDEO_SECS:-17}"
DD="$B/DerivedData-marketing"
# MK_FLAVOR=mas (default): store edition, scheme "macOS AutoClicker (MAS)", Release-MAS, product "OCR AutoClicker".
# MK_FLAVOR=dev: Debug build of the plain scheme.
if [ "${MK_FLAVOR:-mas}" = mas ]; then
  SCHEME="macOS AutoClicker (MAS)"; CONFIG=Release-MAS; PNAME="OCR AutoClicker"
else
  SCHEME="macOS AutoClicker"; CONFIG=Debug; PNAME="macOS AutoClicker"
fi
APP_BIN="$DD/Build/Products/$CONFIG/$PNAME.app/Contents/MacOS/$PNAME"
# MK_APP_BIN: run exactly this binary (e.g. an archived store build) and skip the build; MK_STORE_TMP: isolated-storage root readable by that binary
# (a sandboxed build can only read inside its own container).
[ -n "${MK_APP_BIN:-}" ] && { APP_BIN="$MK_APP_BIN"; MK_SKIP_BUILD=1; }
ST="${MK_STORE_TMP:-$W/tmp}"
DA_BIN="$W/Demo Desk.app/Contents/MacOS/Demo Desk"
APP_X=20; APP_Y=40; APP_W=1280; APP_H=800; DEMO_X=1340; DEMO_Y=40        # screen points, top-left origin
mkdir -p "$W/raw" "$W/refs" "$W/tmp" "$W/specs" "$OUT/screenshots" "$OUT/raw" "$OUT/video"
cd "$W"
log() { echo "[marketing] $*"; }

PIDS=()
track() { PIDS+=("$1"); }
cleanup() {
  for p in "${PIDS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null || true; done
  if [ "${GOT_LOCK:-0}" = 1 ]; then rm -rf "$B/desktop.lock"; fi
}
trap cleanup EXIT

# ---------------------------------------------------------------- build (no desktop needed)
# The store edition is sandboxed; a sandboxed app cannot read the isolated test storage outside its
# container, so the capture build keeps the MAS code path (store UI and wording) but signs with the
# non-sandboxed entitlements file.
ENTARGS=(); [ "${MK_FLAVOR:-mas}" = mas ] && ENTARGS=("CODE_SIGN_ENTITLEMENTS=$APP_SRC/macOS AutoClicker/App/MacOSAutoClicker.entitlements")
if [ "${MK_SKIP_BUILD:-0}" != 1 ]; then
  log "building app from $APP_SRC"
  xcodebuild -project "$APP_SRC/macOS AutoClicker.xcodeproj" -scheme "$SCHEME" -configuration "$CONFIG" \
    -destination 'platform=macOS' -derivedDataPath "$DD" -clonedSourcePackagesDirPath "$B/SourcePackages" \
    CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=Apple Development" DEVELOPMENT_TEAM=H3425WJ3TM PROVISIONING_PROFILE_SPECIFIER= "${ENTARGS[@]}" ${MK_MAS_UI:+"SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG MAS"} build > "$B/logs/marketing-build.log" 2>&1 \
    || { tail -30 "$B/logs/marketing-build.log"; echo "VISUALS_FAIL app build"; exit 1; }
fi
[ -x "$APP_BIN" ] || { echo "VISUALS_FAIL no app binary at $APP_BIN"; exit 1; }
"$REPO/tools/demo-target/build.sh" "$W" >/dev/null
for t in mtool compose record; do swiftc -O -o "$W/$t" "$HERE/$t.swift" 2>/dev/null; done
MT="$W/mtool"

# ---------------------------------------------------------------- desktop lock
if [ "${MK_HAVE_LOCK:-0}" != 1 ]; then
  L="$B/desktop.lock"; waited=0
  until mkdir "$L" 2>/dev/null; do
    owner=$(cat "$L/owner" 2>/dev/null || true); opid=${owner%% *}
    if [ -n "$opid" ] && ! kill -0 "$opid" 2>/dev/null; then rm -rf "$L"; continue; fi
    sleep 10; waited=$((waited+10)); [ $waited -gt 3600 ] && { echo "VISUALS_FAIL lock timeout (held by: $owner)"; exit 1; }
  done
  echo "$$ marketing $(date +%FT%T%z)" > "$L/owner"; GOT_LOCK=1
fi

# ---------------------------------------------------------------- helpers
start_demo() { # args: extra demo args ; sets DEMO_PID
  "$DA_BIN" --x $DEMO_X --y $DEMO_Y "$@" >/dev/null 2>&1 &
  DEMO_PID=$!; track $DEMO_PID; disown $DEMO_PID 2>/dev/null || true
  for _ in $(seq 1 40); do DW=$("$MT" winid "Demo Desk" 2>/dev/null) && break; sleep 0.25; done
  [ -n "${DW:-}" ] || { echo "VISUALS_FAIL demo window"; exit 1; }
  sleep 0.6
}
stop_pid() { kill "$1" 2>/dev/null || true; for _ in 1 2 3 4 5 6 7 8; do kill -0 "$1" 2>/dev/null || return 0; sleep 0.25; done; }
start_app() { # args: uuid, then app args ; sets APP_PID, AW
  local uuid="$1"; shift
  # MK_FAKE=1 (Debug build only): the app is given Demo Desk still frames (files, no screen capture) and Demo Desk's screen rectangle,
  # so the target row reads "Watching: Demo Desk - Demo Desk" without the system picker; its clicks still land on the real Demo Desk window.
  FAKEARGS=()
  if [ "${MK_FAKE:-0}" = 1 ]; then
    local fx fy fw fh; read -r fx fy fw fh <<<"$("$MT" winframe $DW)"
    FAKEARGS=(-uitest-fake-picker YES -uitest-fake-picker-name "Demo Desk — Demo Desk" -uitest-fake-picker-rect "$fx,$fy,$fw,$fh" -uitest-fake-picker-window "$DW,$DEMO_PID"
              -uitest-fake-picker-image "$W/refs/ref-refresh.png,$W/refs/ref-popup.png,$W/refs/ref-continue.png,$W/refs/hold-done.png" -uitest-fake-picker-period 2)
  fi
  MACOS_AUTOCLICKER_UITEST_ID="$uuid" MACOS_AUTOCLICKER_UITEST_TEMP_DIRECTORY="$ST" \
    "$APP_BIN" -ApplePersistenceIgnoreState YES -uitest-marketing YES "${FAKEARGS[@]:-}" "$@" > "$W/app.out" 2>&1 &
  APP_PID=$!; track $APP_PID; disown $APP_PID 2>/dev/null || true
  AW=""
  for _ in $(seq 1 60); do AW=$("$MT" winid "OCR AutoClicker" 2>/dev/null) && break; sleep 0.25; done
  [ -n "$AW" ] || { echo "VISUALS_FAIL app window"; exit 1; }
  sleep 1.5
  # pin the window to exactly ${APP_W}x${APP_H} pt; mtool place re-applies and reads the frame back, and fails if it never matches
  "$MT" place $APP_PID $APP_X $APP_Y $APP_W $APP_H | sed 's/^/  /' || { echo "VISUALS_FAIL window not pinned to ${APP_W}x${APP_H}"; exit 1; }
  sleep 0.5
  # narrow the sidebar so the action rows have room for their full names and trigger chips
  local sx sy sw sh; read -r sx sy sw sh <<<"$("$MT" splitters $APP_PID | head -1)"
  if [ -n "${sx:-}" ]; then "$MT" drag $sx $((sy + 300)) $((sx - 110)) $((sy + 300)) >/dev/null; sleep 0.6; fi
}
capw() { # capw <wid> <file>
  screencapture -o -x -l "$1" "$2"
}
# capa <file>: capture the app window only while it is the active (key) window, at the pinned size.
# The click on Demo Desk makes Demo Desk frontmost, which would grey out the app's Stop button and toggles.
capa() {
  local f="$1" n=0 px want
  want=$(( APP_W * ${SC:-2} ))
  while [ $n -lt 5 ]; do
    "$MT" ensure $APP_PID >/dev/null || { echo "VISUALS_FAIL app could not be made active"; exit 1; }
    capw "$AW" "$f"
    if [ "$("$MT" isactive $APP_PID)" = 1 ]; then
      px=$(sips -g pixelWidth "$f" | awk '/pixelWidth/{print $2}')
      [ "$px" = "$want" ] || { echo "VISUALS_FAIL $f is ${px}px wide, expected $want"; exit 1; }
      return 0
    fi
    n=$((n+1))
  done
  echo "VISUALS_FAIL app lost focus while capturing $f"; exit 1
}
capapp() { capa "$W/raw/$1.png"; }
# pick_window: Choose Window... -> macOS picker -> click Demo Desk -> Share This Window -> app shows "Watching: Demo Desk".
# The picker is driven by mtool pick, which checks every step (picker present, target highlighted, button inside the target).
# Nothing else is ever clicked; if the picker or any system alert is not what is expected, a full-screen shot is kept and the run stops.
pick_window() {
  local try
  if [ "${MK_FAKE:-0}" = 1 ]; then
    "$MT" ensure $APP_PID >/dev/null || { echo "VISUALS_FAIL app not active"; exit 1; }
    "$MT" press $APP_PID chooseWindowButton >/dev/null || { echo "VISUALS_FAIL Choose Window button not found"; exit 1; }
    sleep 2.5
    "$MT" axdump $APP_PID 20 > "$W/fake-ax.txt" 2>&1
    # the "Watching:" line is a plain SwiftUI Text that the AX dump does not list; keep a full-screen shot of the picked state for review
    screencapture -x "$W/raw/_fake-picked.png"
    return 0
  fi
  for try in 1 2; do
    # operator rule: Escape first, then confirm that no "Share a Window" bar is on screen before opening the picker
    "$MT" key 53 >/dev/null; sleep 1.2
    if "$MT" wlist | grep -q SharedContentPicker; then
      screencapture -x "$W/raw/_picker-fail.png"; echo "VISUALS_FAIL a Share a Window picker is still on screen after Escape (screen kept at $W/raw/_picker-fail.png)"; exit 1
    fi
    "$MT" ensure $APP_PID >/dev/null || { echo "VISUALS_FAIL app not active before picking"; exit 1; }
    "$MT" press $APP_PID chooseWindowButton >/dev/null || { echo "VISUALS_FAIL Choose Window button not found"; exit 1; }
    if "$MT" pick $APP_PID $DW "Demo Desk" 2>"$W/pick.err" | sed 's/^/  /'; [ ${PIPESTATUS[0]} -eq 0 ]; then sleep 0.8; return 0; fi
    cat "$W/pick.err"; screencapture -x "$W/raw/_picker-fail.png"
    # build 6: after a stuck present the app shows Cancel and retry (same button): Escape, then one retry only
    if [ $try -eq 1 ]; then log "picker not usable, Escape then one retry"; fi
  done
  echo "VISUALS_FAIL window picker failed twice (screen kept at $W/raw/_picker-fail.png)"; exit 1
}

# ---------------------------------------------------------------- 1. reference screenshots (real crops of Demo Desk)
log "capturing reference screenshots"
for spec in idle:12:ref-refresh popup:34:ref-popup complete:48:ref-continue working:20:hold-working done:20:hold-done; do
  IFS=: read hold cnt name <<<"$spec"
  start_demo --hold "$hold" --count "$cnt" --timeout 60
  capw "$DW" "$W/refs/$name.png"
  [ "$hold" = idle ] && read -r _ _ DWW DWH <<<"$("$MT" winframe $DW)"
  stop_pid $DEMO_PID
done
TB=$((DWH - 740))                       # title bar height in points
SC=$(( $(sips -g pixelWidth "$W/refs/ref-refresh.png" | awk '/pixelWidth/{print $2}') / DWW ))   # backing scale
log "demo window ${DWW}x${DWH}pt, title bar ${TB}pt, scale ${SC}x"
# sync and done thumbnails: real crops of the "done" frame (content points + title bar) * scale
"$MT" crop "$W/refs/hold-done.png" "$W/refs/ref-sync.png" $((390*SC)) $(((560+TB-10)*SC)) $((110*SC)) $((110*SC)) >/dev/null
"$MT" crop "$W/refs/hold-done.png" "$W/refs/ref-done.png" $((60*SC)) $(((150+TB-10)*SC)) $((110*SC)) $((110*SC)) >/dev/null

# ---------------------------------------------------------------- 2. live sessions
grab() { "$MT" ensure $APP_PID >/dev/null; "$W/grab" --pid $APP_PID --out "$W/raw/$1.png" "${@:2}" | sed 's/^/  /'; }
esc() { "$MT" key 53 >/dev/null; sleep 0.5; }

# session <tag> <Dark|Light> <seconds> <record 0|1> <captures 0|1>
session() {
  local tag="$1" look="$2" secs="$3" rec="$4" caps="$5"
  log "session $tag ($look, ${secs}s, record=$rec, captures=$caps)"
  local lookargs=(-AppleInterfaceStyle Dark); [ "$look" = Light ] && lookargs=(-NSRequiresAquaSystemAppearance YES)
  local dlog="$W/demo-$tag.log"; rm -f "$dlog"
  start_demo --log "$dlog" --timeout $((secs + 120))
  local uuid; uuid=$(uuidgen)
  "$HERE/seed-project.sh" "$ST" "$uuid" "$W/refs" "$TB" "$SC" "$DW" >/dev/null
  start_app "$uuid" "${lookargs[@]}" -uitest-skip-onboarding YES
  [ "$rec" = 1 ] || pick_window
  if [ "$caps" = 1 ]; then capapp "$tag-app-idle"; capw "$DW" "$W/raw/$tag-demo-menu.png"; fi
  local recpid=""
  if [ "$rec" = 1 ]; then
    # the recording starts BEFORE the picker so the take shows Choose Window, the macOS picker and "Watching" (whole display,
    # but only these three apps' windows are in the picture; the rest of the desktop stays out)
    rm -f "$W/rec.ready"
    local bg="#2A2D34,#17191E"; [ "$look" = Light ] && bg="#EAF0FA,#C8D6F0"
    "$W/record" --out "$W/demo-raw-$tag.mp4" --seconds $((secs + 14)) --apps "OCR AutoClicker,Demo Desk,Control Centre" --fit 1.0 --size 1920x1080 \
      --bg "$bg" --ready-file "$W/rec.ready" > "$W/record-$tag.out" 2>&1 &
    recpid=$!; track $recpid
    for _ in $(seq 1 40); do [ -e "$W/rec.ready" ] && break; sleep 0.25; done
    sleep 2.0
    pick_window
    sleep 1.5
  fi
  # The timed (interval) action would take over the click marker in the live preview, so it stays off
  # until the first pop-up click has been captured; it is switched back on right after (all five rows on).
  local reen=0
  interval_toggle
  "$MT" press $APP_PID startStopButton >/dev/null
  # Demo Desk takes focus on every click; keep the app window active (checked every 30 ms) so Stop and toggles never grey out.
  "$MT" keepactive $APP_PID $((secs + 20)) >/dev/null 2>&1 &
  local kapid=$!; track $kapid; disown $kapid 2>/dev/null || true
  local t0 seen=1 line el; t0=$(date +%s)
  local done_list=" "
  while [ $(( $(date +%s) - t0 )) -lt "$secs" ]; do
    sleep 0.1
    local n; n=$(wc -l < "$dlog")
    while [ "$seen" -lt "$n" ]; do
      seen=$((seen+1)); line=$(sed -n "${seen}p" "$dlog"); el=$(echo "$line" | cut -f4)
      if [ "$el" = dismiss ] && [ "$reen" = 0 ] && [ "$caps" != 1 ]; then reen=1; interval_toggle; fi
      [ "$caps" = 1 ] || continue
      case "$done_list" in *" $el "*) continue;; esac
      done_list="$done_list$el "
      case "$el" in
        EVENT:popup_shown) sleep 0.2; capw "$DW" "$W/raw/$tag-demo-popup.png";;
        dismiss) # burst of 6 right after the click: the marker and the "Fired:" caption fade in ~1.2 s
            for i in 1 2 3 4 5 6; do capa "$W/raw/$tag-burst-$i.png"; sleep 0.05; done
            reen=1; interval_toggle;;
        refresh|continue|done) sleep 0.22; capapp "$tag-app-$el"
            [ "$el" = refresh ] && capw "$DW" "$W/raw/$tag-demo-working.png";;
        EVENT:phase_complete) sleep 0.3; capw "$DW" "$W/raw/$tag-demo-complete.png"; capapp "$tag-app-complete";;
      esac
    done
  done
  "$MT" press $APP_PID startStopButton >/dev/null
  sleep 2
  if [ -n "$recpid" ]; then wait $recpid || true; cat "$W/record-$tag.out"; fi
  stop_pid $kapid
  cp "$dlog" "$W/raw/$tag-demo-click.log"
  if [ "$caps" = 1 ]; then
    sleep 0.3; capa "$W/raw/$tag-app-stopped.png"
  fi
  set +e   # menu/popover captures are best effort; missing frames are reported by the spec check
  if [ "$tag" = main ] || [ "$tag" = light ]; then
    log "menus and popovers (grab: this app's windows only, transparent background)"
    "$MT" press $APP_PID sortByActivitySwitch >/dev/null; sleep 0.8
    capa "$W/raw/$tag-app-sorted.png"
    "$MT" rclick $((APP_X + 110)) $((APP_Y + 112)) >/dev/null; sleep 0.9
    grab $tag-f7-context
    esc
    "$MT" press $APP_PID projectOptionsButton >/dev/null; sleep 1
    esc
    "$MT" key 43 cmd >/dev/null; sleep 1.8
    grab $tag-f5-settings --title "${MK_SETTINGS_TITLE:-Hotkey}"
    # close Settings by its own close button: Cmd-W closed the main window when that was key
    "$MT" closewin $APP_PID "${MK_SETTINGS_TITLE:-Hotkey}" >/dev/null || "$MT" key 13 cmd >/dev/null; sleep 0.6
  fi
  if [ "$tag" = main ] || [ "$tag" = light ]; then
    # Settings was just closed: bring the main window back to the front before pressing the row's Edit button
    "$MT" ensure $APP_PID >/dev/null; sleep 0.8
    "$MT" press $APP_PID "Edit Dismiss the pop-up" >/dev/null || { "$MT" key 53 >/dev/null; "$MT" ensure $APP_PID >/dev/null; sleep 1; "$MT" press $APP_PID "Edit Dismiss the pop-up" >/dev/null || { screencapture -x "$W/raw/_edit-fail.png"; "$MT" axdump $APP_PID 24 > "$W/edit-ax.txt" 2>&1; }; }; sleep 1.5
    capa "$W/raw/$tag-editor-top.png"
    "$MT" pressn $APP_PID AXPopUpButton 0 sheet >/dev/null; sleep 0.9; grab $tag-f4-gesture; esc
    "$MT" pressn $APP_PID AXPopUpButton 1 sheet >/dev/null; sleep 0.9; grab $tag-f4-trigger; esc
    "$MT" scroll $((APP_X + 600)) $((APP_Y + 375)) -30 >/dev/null; sleep 1; capa "$W/raw/$tag-editor-watch-area.png"
    "$MT" scroll $((APP_X + 600)) $((APP_Y + 375)) -45 >/dev/null; sleep 1; capa "$W/raw/$tag-editor-ocr-a.png"
    "$MT" scroll $((APP_X + 600)) $((APP_Y + 375)) -25 >/dev/null; sleep 1; capa "$W/raw/$tag-editor-ocr.png"
    "$MT" scroll $((APP_X + 600)) $((APP_Y + 375)) -25 >/dev/null; sleep 1; capa "$W/raw/$tag-editor-ocr-b.png"
    "$MT" press $APP_PID Cancel >/dev/null; sleep 0.5
  fi
  set -e
  stop_pid $APP_PID; stop_pid $DEMO_PID
}
# MK_INTERVAL_OFF=1 keeps the timed action off until the first pop-up click was captured (cleaner click marker).
interval_toggle() { [ "${MK_INTERVAL_OFF:-0}" = 1 ] && "$MT" pressn $APP_PID AXCheckBox 3 Enabled >/dev/null; return 0; }
want() { case ",${MK_STEPS:-main,video,light,onboarding}," in *",$1,"*) return 0;; *) return 1;; esac; }
want main && session main Dark 30 0 1
if want video; then
  for vt in "video Dark" "videol Light"; do
    set -- $vt
    for attempt in 1 2 3; do
      session "$1" "$2" "$SECS" 1 0
      # a usable take shows a full loop: Refresh, two pop-ups dismissed, Continue
      c=$(awk -F'\t' '$4=="dismiss"' "$W/demo-$1.log" | wc -l); t=$(awk -F'\t' '$4=="continue"' "$W/demo-$1.log" | wc -l)
      [ "$c" -ge 2 ] && [ "$t" -ge 1 ] && break
      log "video take $1 attempt $attempt incomplete (dismiss=$c continue=$t); retrying"
      [ "$attempt" = 3 ] && { echo "VISUALS_FAIL no complete $1 take"; exit 1; }
    done
  done
fi
want light && session light Light 18 0 1

# ---------------------------------------------------------------- 3. permission onboarding (light)
# The card shows the app's own path; run a copy from /Applications so no home-folder name is on screen.
if want onboarding; then
  log "onboarding"
  NEUTRAL="/Applications/OCR AutoClicker.app"
  if [ -e "$NEUTRAL" ]; then echo "VISUALS_FAIL $NEUTRAL already exists; refusing to touch it"; exit 1; fi
  cp -R "$(dirname "$APP_BIN")/../.." "$NEUTRAL"
  APP_BIN="$NEUTRAL/Contents/MacOS/$PNAME"
  start_demo --hold idle --timeout 60
  start_app "$(uuidgen)" -NSRequiresAquaSystemAppearance YES -uitest-onboarding-test YES
  sleep 2; "$MT" ensure $APP_PID >/dev/null; capw "$AW" "$W/raw/onboarding.png"
  stop_pid $APP_PID; stop_pid $DEMO_PID
  rm -rf "$NEUTRAL"
fi

# release the desktop before the CPU-only work
if [ "${GOT_LOCK:-0}" = 1 ]; then rm -rf "$B/desktop.lock"; GOT_LOCK=0; fi

# ---------------------------------------------------------------- 4. video post-processing
log "encoding video"
# App Preview spec (Mac): 1920x1080, 15-30 s, <=30 fps, H.264 High 4.0 at ~10 Mbit/s, stereo 256 kbit/s AAC 48 kHz. The recordings have no sound,
# so a silent stereo track is added. One preview per look; a poster frame (PNG) is taken from the running part.
rm -f "$OUT/video/demo.mp4" "$OUT/video/app-preview.mov"
mkdir -p "$W/frames"
VDUR=0
for vt in "video dark" "videol light"; do
  set -- $vt
  [ -s "$W/demo-raw-$1.mp4" ] || continue
  ffmpeg -v error -y -i "$W/demo-raw-$1.mp4" -f lavfi -i anullsrc=channel_layout=stereo:sample_rate=48000 -t 29.5 \
    -vf "fps=30,format=yuv420p" -c:v libx264 -profile:v high -level 4.0 -b:v 10M -maxrate 12M -bufsize 20M -preset slow \
    -c:a aac -b:a 256k -ar 48000 -ac 2 -shortest -movflags +faststart "$OUT/video/app-preview-$2.mov"
  VDUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$OUT/video/app-preview-$2.mov")
  ffprobe -v error -show_entries stream=codec_name,profile,level,width,height,r_frame_rate,channels,sample_rate:format=duration,size -of compact "$OUT/video/app-preview-$2.mov"
  for t in 3 9 15 20; do ffmpeg -v error -y -ss $t -i "$OUT/video/app-preview-$2.mov" -frames:v 1 "$W/frames/$2-$t.png"; done
done

# ---------------------------------------------------------------- 5. composite
# Spec files use @RAW@ (raw captures) and @ART@ (docs/appstore/art backgrounds); compose blurs/darkens backgrounds itself.
[ "${MK_NO_COMPOSE:-0}" = 1 ] && { echo "VISUALS_RAW_OK (compose skipped)"; exit 0; }
log "compositing"
rm -f "$OUT/screenshots/"*.png
shots=0
for spec in "$HERE"/specs/*.json; do
  name=$(basename "$spec")
  sed -e "s#@RAW@#$W/raw#g" -e "s#@ART@#$OUT/art#g" "$spec" > "$W/specs/$name"
  "$W/compose" "$W/specs/$name" "$OUT/screenshots/${name%.json}.png" >/dev/null && shots=$((shots+1))
done
cp "$W/raw/"*.png "$OUT/raw/"
echo "VISUALS_OK shots=$shots video=$OUT/video seconds=$VDUR"
