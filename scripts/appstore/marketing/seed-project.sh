#!/bin/bash
# Writes the "Daily routine" demo project into the app's isolated test storage.
# Usage: seed-project.sh <storage-temp-dir> <uuid> <refs-dir> <titlebar-pts> <scale> <demo-window-id>
#   refs-dir holds ref-refresh/popup/continue.png (full Demo Desk window captures) and ref-sync/done.png (crops).
#   The window picker matches owner + CGWindowID exactly, so the live Demo Desk window id is stored.
# Dismiss clicks at x=395, on the right of the button (button spans 150..410, label ends near 358), so the marker sits beside the word.
# Click points are capture-image pixels: (window-content point + title bar) * display scale.
set -euo pipefail
TMPD="$1"; UUID="$2"; REFS="$3"; TB="$4"; S="$5"; WID="$6"
ROOT="$TMPD/macOS-autoclicker-uitests/$UUID"
P="$ROOT/projects/Daily routine"
rm -rf "$ROOT"; mkdir -p "$P/screenshots"
cp "$REFS/ref-refresh.png" "$REFS/ref-popup.png" "$REFS/ref-continue.png" "$REFS/ref-sync.png" "$REFS/ref-done.png" "$P/screenshots/"
px() { awk -v v="$1" -v s="$S" 'BEGIN{printf "%d", v*s}'; }
WIN_H=$((740 + TB))
nrm() { awk -v v="$1" -v h="$WIN_H" 'BEGIN{printf "%.4f", v/h}'; }
REFRESH_X=$(px 280); REFRESH_Y=$(px $((390 + TB)))
DIS_X=$(px 395);  DIS_Y=$(px $((465 + TB)))
CONT_X=$(px 280);  CONT_Y=$(px $((480 + TB)))
SYNC_X=$(px 445); SYNC_Y=$(px $((605 + TB)))
DONE_X=$(px 115); DONE_Y=$(px $((195 + TB)))
cat > "$P/timeline.json" <<JSON
{
  "name": "Daily routine",
  "loop": false,
  "loop_count": 1,
  "actions": [
    { "delay_ms": 0, "x": $REFRESH_X, "y": $REFRESH_Y, "click_type": "single", "duration_ms": 100, "label": "Click Refresh",
      "threshold": 0.85, "enabled": true, "repeat_count": 1, "screenshot_path": "ref-refresh.png",
      "cooldown_ms": 1500,
      "match_area": { "x": 0.2, "y": $(nrm 350), "width": 0.6, "height": $(nrm 148) } },
    { "delay_ms": 0, "x": $DIS_X, "y": $DIS_Y, "click_type": "single", "duration_ms": 100, "label": "Dismiss the pop-up",
      "threshold": 0.95, "enabled": true, "repeat_count": 1, "screenshot_path": "ref-popup.png", "match_texts": "Dismiss",
      "cooldown_ms": 1500,
      "match_area": { "x": 0.0893, "y": $(nrm 262), "width": 0.8214, "height": $(nrm 300) } },
    { "delay_ms": 0, "x": $CONT_X, "y": $CONT_Y, "click_type": "single", "duration_ms": 100, "label": "Press Continue",
      "threshold": 0.95, "enabled": true, "repeat_count": 1, "screenshot_path": "ref-continue.png", "match_texts": "Continue",
      "cooldown_ms": 1500,
      "match_area": { "x": 0.0, "y": $(nrm 222), "width": 1.0, "height": $(nrm 340) } },
    { "delay_ms": 0, "x": $SYNC_X, "y": $SYNC_Y, "click_type": "single", "duration_ms": 100, "label": "Every 2 s: click",
      "threshold": 0.85, "enabled": true, "repeat_count": 1, "screenshot_path": "ref-sync.png", "trigger_type": "interval", "after_index": 1, "interval_ms": 2000 },
    { "delay_ms": 700, "x": $DONE_X, "y": $DONE_Y, "click_type": "single", "duration_ms": 100, "label": "Click Done",
      "threshold": 0.85, "enabled": true, "repeat_count": 1, "screenshot_path": "ref-done.png", "trigger_type": "after_trigger", "after_index": 2 }
  ]
}
JSON
cat > "$P/settings.json" <<JSON
{
  "threshold": 0.85,
  "monitor_interval_ms": 400,
  "background_click": false,
  "match_method": "ssim",
  "stop_after_fires": 50,
  "stop_after_seconds": 120,
  "target": { "kind": "window", "owner": "Demo Desk", "windowID": $WID }
}
JSON
# two empty companion projects so the sidebar shows a realistic list
for extra in "Refresh report" "Setup assistant"; do
  mkdir -p "$ROOT/projects/$extra/screenshots"
  printf '{\n  "name": "%s",\n  "loop": false,\n  "loop_count": 1,\n  "actions": []\n}\n' "$extra" > "$ROOT/projects/$extra/timeline.json"
  printf '{\n  "threshold": 0.85,\n  "monitor_interval_ms": 500,\n  "background_click": false,\n  "match_method": "ssim",\n  "target": { "kind": "window", "owner": "", "windowID": 0 }\n}\n' > "$ROOT/projects/$extra/settings.json"
done
echo "SEED_OK $P"
