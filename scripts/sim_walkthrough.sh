#!/bin/bash
# Manual Simulator walkthrough (.github/workflows/sim-walkthrough.yml). Debug builds only, through the
# walkthrough harness (App/WalkthroughHarness.swift, -HopeWalkthrough). Placeholder data only (NAME_A,
# FACT_A, drawn colour pictures); no model is ever loaded or downloaded, so warm-ups, photo drawing and heat
# are not part of it.
#
# 1. Scenarios on a standard iPhone: first launch, setup, the chat with history, leaving for another app and
#    coming back, kill and reopen.
# 2. Every screen, screenshotted on a standard iPhone at normal text and at the largest accessibility text,
#    and on the smallest iPhone the runner has at normal text.
# Writes PNGs and report.md to <out dir>. Exits 1 if Hope crashed on any screen (screenshots are kept).
#   sim_walkthrough.sh <path to Hope.app> <out dir>
set -uo pipefail
APP="$1"; OUT="$2"; BUNDLE=com.grahamdeno.hope
mkdir -p "$OUT"
REPORTS="$HOME/Library/Logs/DiagnosticReports"
REPORT="$OUT/report.md"
crashes=0

SCREENS="chatHome herSheet chatGallery download setup lock bookshelf compose storyWriting comics newComic found
following captions gifMaker addFromLink sendLater whoSheIs profile memoryPage memory storage backup lovedReplies rooms
herCamera herCameraAdvanced herMind herMindAdvanced deeperThinking herVoice herVoiceAdvanced writesFirst
writesFirstAdvanced whatSheMakes nightlyComic whatSheNotices whatSheNoticesAdvanced betweenUs betweenUsAdvanced decoy
intruders jobs nightMode"

# A device type id by name pattern, newest first; empty when the runner has none.
device_type() {
  xcrun simctl list devicetypes -j | python3 -c '
import json, re, sys
pattern = re.compile(sys.argv[1])
types = [t for t in json.load(sys.stdin)["devicetypes"] if pattern.search(t["name"])]
print(types[-1]["identifier"] if types else "")' "$1"
}
RUNTIME=$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
r = [x for x in json.load(sys.stdin)["runtimes"] if x.get("platform") == "iOS" and x.get("isAvailable")]
print(r[-1]["identifier"] if r else "")')
STANDARD_TYPE=$(device_type '^iPhone [0-9]+$')
SMALL_TYPE=$(device_type '^iPhone (SE|[0-9]+e)')
[ -n "$RUNTIME" ] && [ -n "$STANDARD_TYPE" ] || { echo "No iOS runtime or iPhone device type" >&2; exit 1; }

make_device() {
  local name="$1" type="$2"
  local udid; udid=$(xcrun simctl create "$name" "$type" "$RUNTIME")
  xcrun simctl boot "$udid" >&2
  xcrun simctl bootstatus "$udid" -b >/dev/null
  xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 \
    --cellularBars 4 --wifiBars 3 >/dev/null 2>&1 || true
  xcrun simctl install "$udid" "$APP" >&2
  echo "$udid"
}

# Launches Hope with the given arguments, waits, screenshots, and records whether it is still running.
#   shot <udid> <file name> <seconds> <args...>
shot() {
  local udid="$1" file="$2" wait="$3"; shift 3
  local before; before=$(ls "$REPORTS" 2>/dev/null | wc -l)
  local out; out=$(xcrun simctl launch "$udid" "$BUNDLE" "$@" 2>&1)
  local pid="${out##*: }"
  sleep "$wait"
  xcrun simctl io "$udid" screenshot --type=png "$OUT/$file.png" >/dev/null 2>&1
  local result="ok"
  if ! kill -0 "$pid" 2>/dev/null; then
    result="**CRASHED**"; crashes=$((crashes + 1))
    local after; after=$(ls "$REPORTS" 2>/dev/null | wc -l)
    local ips; ips=$(ls -t "$REPORTS"/Hope*.ips 2>/dev/null | head -1)
    if [ "$after" -gt "$before" ] && [ -n "$ips" ]; then cp "$ips" "$OUT/$file-crash.ips"; fi
  else
    result="ok, $(( $(ps -o rss= -p "$pid" | tr -d ' ') / 1024 )) MB"
  fi
  echo "| $file | $result |" >> "$REPORT"
  echo "$file: $result"
}

{
  echo "# Hope Simulator walkthrough"
  echo
  echo "Runtime: $RUNTIME. Standard iPhone: $STANDARD_TYPE. Small iPhone: ${SMALL_TYPE:-none on this runner}."
  echo "Placeholder data only. No model is loaded or downloaded, so waits, photos and heat are not shown."
  echo
  echo "| Screenshot | Result |"
  echo "|---|---|"
} > "$REPORT"

STANDARD=$(make_device "Walkthrough standard" "$STANDARD_TYPE")

# 1. Scenarios. The real app (RootView) on the Simulator's own store.
xcrun simctl terminate "$STANDARD" "$BUNDLE" >/dev/null 2>&1
shot "$STANDARD" "scenario-01-first-launch" 10 -HopeWalkthrough app -HopeWalkthroughModels missing
xcrun simctl terminate "$STANDARD" "$BUNDLE" >/dev/null 2>&1
shot "$STANDARD" "scenario-02-setup-first-question" 8 -HopeWalkthrough app -HopeWalkthroughModels ready
xcrun simctl terminate "$STANDARD" "$BUNDLE" >/dev/null 2>&1
xcrun simctl uninstall "$STANDARD" "$BUNDLE"; xcrun simctl install "$STANDARD" "$APP"
shot "$STANDARD" "scenario-03-chat-with-history" 10 -HopeWalkthrough app -HopeWalkthroughModels ready -HopeWalkthroughSeed 1
xcrun simctl launch "$STANDARD" com.apple.Preferences >/dev/null 2>&1
sleep 4
xcrun simctl io "$STANDARD" screenshot --type=png "$OUT/scenario-04-left-for-another-app.png" >/dev/null 2>&1
echo "| scenario-04-left-for-another-app | taken |" >> "$REPORT"
shot "$STANDARD" "scenario-05-came-back" 6 -HopeWalkthrough app -HopeWalkthroughModels ready
xcrun simctl terminate "$STANDARD" "$BUNDLE" >/dev/null 2>&1
sleep 2
shot "$STANDARD" "scenario-06-reopened-after-kill" 10 -HopeWalkthrough app -HopeWalkthroughModels ready
xcrun simctl terminate "$STANDARD" "$BUNDLE" >/dev/null 2>&1

# 2. Every screen.
screens() {
  local udid="$1" tag="$2"
  for screen in $SCREENS; do
    xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1
    local models=ready
    [ "$screen" = download ] && models=missing
    shot "$udid" "$tag-$screen" 6 -HopeWalkthrough "$screen" -HopeWalkthroughModels "$models"
  done
  xcrun simctl terminate "$udid" "$BUNDLE" >/dev/null 2>&1
}
screens "$STANDARD" "standard"
xcrun simctl ui "$STANDARD" content_size accessibility-extra-extra-extra-large
screens "$STANDARD" "largest-text"
xcrun simctl ui "$STANDARD" content_size large
xcrun simctl shutdown "$STANDARD"

if [ -n "$SMALL_TYPE" ]; then
  SMALL=$(make_device "Walkthrough small" "$SMALL_TYPE")
  screens "$SMALL" "small-phone"
  xcrun simctl shutdown "$SMALL"
fi

echo
echo "Screens that crashed: $crashes"
echo >> "$REPORT"
echo "Screens that crashed: $crashes" >> "$REPORT"
[ "$crashes" -eq 0 ]
