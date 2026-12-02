#!/bin/bash
# CI only: opens Studio screens and the chat's photo gallery in the iPhone Simulator through the Debug-only UI test harness
# (HopeApp.swift, -HopeUITest) and fails if the app crashes or is gone after opening them.
# Prints the memory the app uses with each screen open, and the crash report if there is one.
#   ui_smoke.sh <simulator udid> <path to Hope.app>
set -uo pipefail
UDID="$1"; APP="$2"; BUNDLE=com.grahamdeno.hope
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl install "$UDID" "$APP"
REPORTS="$HOME/Library/Logs/DiagnosticReports"
status=0
run() {
  local screen="$1" photos="$2" side="$3"
  local before; before=$(ls "$REPORTS" 2>/dev/null | wc -l)
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  local out; out=$(xcrun simctl launch "$UDID" "$BUNDLE" -HopeUITest "$screen" -HopeUITestPhotos "$photos" -HopeUITestSide "$side")
  local pid="${out##*: }"
  local mem=""
  for t in 5 10 15 20; do
    sleep 5
    kill -0 "$pid" 2>/dev/null && mem="$mem ${t}s:$(( $(ps -o rss= -p "$pid" | tr -d ' ') / 1024 ))MB"
  done
  # What the main thread is doing 20 s in (a stuck main thread shows the same frames throughout).
  if kill -0 "$pid" 2>/dev/null && sample "$pid" 2 -file "$RUNNER_TEMP/sample-$screen-$photos.txt" >/dev/null 2>&1; then
    echo "--- main thread, 20 s in ($screen, $photos pictures), heaviest frames:"
    awk '/^Call graph:/{f=1} f && /Thread_[0-9]+/ {n++} f && n==1' "$RUNNER_TEMP/sample-$screen-$photos.txt" \
      | grep -E "Thread_|SwiftUI|Hope|AttributeGraph|ImageIO|UIKit|CoreData|SwiftData|mach_msg" | cut -c1-200 | head -30
  fi
  sleep 5
  echo "memory over time:$mem"
  if kill -0 "$pid" 2>/dev/null; then
    local rss; rss=$(ps -o rss= -p "$pid" | tr -d ' ')
    echo "RUNNING $screen ($photos pictures, ${side} px): still running after 25 s, memory $((rss / 1024)) MB"
    local data; data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null)
    # In-between can take ~37 s (Vision flow on 2 pairs); wait for both OK lines, up to 70 s from launch.
    if [ "$screen" = motionGIF ] && [ -n "$data" ]; then
      for _ in 1 2 3 4 5 6 7 8 9; do
        if grep -q "MOTION WARP OK: 24 frames" "$data/tmp/hope-uitest.txt" 2>/dev/null \
           && grep -q "MOTION INBETWEEN OK: 12 frames" "$data/tmp/hope-uitest.txt" 2>/dev/null; then
          break
        fi
        kill -0 "$pid" 2>/dev/null || break
        sleep 5
      done
    fi
    [ -n "$data" ] && cat "$data/tmp/hope-uitest.txt" 2>/dev/null && echo
    # The harness writes a heartbeat from the main thread every 3 s. If they stop, the main
    # thread is stuck (on a phone the system kills a stuck app), which counts as a crash.
    local last; last=$(grep "main thread alive" "$data/tmp/hope-uitest.txt" 2>/dev/null | tail -1 | awk '{print int($1)}')
    if [ -z "$last" ] || [ "$last" -lt 18 ]; then
      echo "FAIL $screen ($photos pictures, ${side} px): the main thread is stuck (last heartbeat: ${last:-none} s)"
      status=1
    elif [ "$screen" = redditGIF ] && ! grep -q "VIDEO GIF OK" "$data/tmp/hope-uitest.txt" 2>/dev/null; then
      echo "FAIL $screen: the test clip didn't become a GIF"
      status=1
    elif [ "$screen" = motionGIF ] && ! { grep -q "MOTION WARP OK: 24 frames" "$data/tmp/hope-uitest.txt" && grep -q "MOTION INBETWEEN OK: 12 frames" "$data/tmp/hope-uitest.txt"; } 2>/dev/null; then
      # GIF motion: Warp makes a 24-frame loop and In-between fills 5 frames between each pair.
      echo "FAIL $screen: the motion GIFs weren't made"
      status=1
    elif [ "$screen" = rangedFetch ] && ! grep -qE "RANGED OK: 12 of 12 MB, tries ended: \[lost -?[0-9]+, stalled\], ranges asked: \[(none, )+bytes=[1-9][0-9]*-" "$data/tmp/hope-uitest.txt" 2>/dev/null; then
      # Whole, checked file after a drop and a stall, with a Range request to pick up. A drop can
      # be retried once before the range request (CI showed [none, none, bytes=3145728-]).
      echo "FAIL $screen: the download didn't resume to a whole, checked file"
      status=1
    elif [ "$screen" = bigHash ] && ! grep -qE "HASH OK.*peak ([0-9]{1,2}|[1-3][0-9]{2}) MB" "$data/tmp/hope-uitest.txt" 2>/dev/null; then
      # Checking a 3 GB file must stay under 400 MB (build 14 kept all of it in memory).
      echo "FAIL $screen: checking a 3 GB download didn't finish within 400 MB"
      status=1
    else
      echo "PASS $screen ($photos pictures, ${side} px): still running and the main thread answering after 25 s"
    fi
  else
    echo "FAIL $screen ($photos pictures, ${side} px): the app is gone (crashed) after opening it"
    status=1
  fi
  local report; report=$(ls -t "$REPORTS"/Hope*.ips 2>/dev/null | head -1)
  if [ -n "$report" ] && [ "$(ls "$REPORTS" | wc -l)" -gt "$before" ]; then
    echo "--- crash report: $report"
    python3 - "$report" <<'PY'
import json, sys
text = open(sys.argv[1]).read()
head, _, body = text.partition("\n")
d = json.loads(body)
print("exception:", d.get("exception"), "termination:", d.get("termination", {}).get("indicator"))
for t in d.get("threads", []):
    if t.get("triggered"):
        imgs = d.get("usedImages", [])
        for f in t.get("frames", [])[:25]:
            img = imgs[f["imageIndex"]].get("name", "?") if f.get("imageIndex") is not None and f["imageIndex"] < len(imgs) else "?"
            print(f"  {img}  {f.get('symbol', '?')}  {f.get('sourceFile', '')}:{f.get('sourceLine', '')}")
asi = d.get("asi")
if asi: print("asi:", asi)
PY
  fi
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
}
run captions 40 2048
run studioGIF 2 1024
run studioGIF 60 2048
run gifMaker 60 2048
run chatGIF 2 1024
run chatGallery 80 2048
run galleryPager 80 2048
run redditGIF 2 1024
run bigHash 0 512
run rangedFetch 0 512
run motionGIF 0 512

# Background pictures: a 12 s stand-in job; the app is sent to the background 4 s in (Settings is
# opened over it) and must finish the job there, then comes back to the front.
bg() {
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
  xcrun simctl launch "$UDID" "$BUNDLE" -HopeUITest backgroundRender -HopeUITestPhotos 0 -HopeUITestSide 512 >/dev/null
  sleep 4
  xcrun simctl launch "$UDID" com.apple.Preferences >/dev/null
  sleep 16
  xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
  sleep 4
  local data; data=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null)
  local notes="$data/tmp/hope-uitest.txt"
  grep "BG " "$notes" 2>/dev/null
  if ! grep -q "BG CHECKS OK" "$notes" 2>/dev/null; then
    echo "FAIL backgroundRender: the queue or Info.plist checks failed"; status=1
  elif ! grep -q "BG PHASE background" "$notes" 2>/dev/null; then
    echo "FAIL backgroundRender: the app never went to the background"; status=1
  elif grep -q "BG JOB DONE" "$notes" 2>/dev/null; then
    # Steps that ran while in the background, before he came back.
    local away; away=$(awk '/BG PHASE background/{b=1} b && /BG PHASE (inactive|active)/{b=0} b && /BG STEP .* app background/{n++} END{print n+0}' "$notes")
    echo "PASS backgroundRender: the job finished cleanly, $away steps ran in the background before the app came back ($(grep -o 'BG PLAN.*' "$notes" | head -1))"
  elif grep -q "BG JOB STOPPED" "$notes" 2>/dev/null; then
    echo "PASS backgroundRender: the time ran out and the job was stopped and kept queued cleanly"
  else
    echo "FAIL backgroundRender: the job neither finished nor stopped cleanly in the background"; status=1
  fi
  xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
}
bg
exit $status
