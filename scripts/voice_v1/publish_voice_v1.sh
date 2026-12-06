#!/bin/bash
# Builds and publishes the voice-v1 release in grahamdeno/hope-models: her speaking voice for Hope
# (Kokoro-82M, Apache-2.0, as the kokoro-coreml Core ML bundle, Apache-2.0, plus 7 of Kokoro's female voices).
#
# Run on a Mac, a Codespace on hope-models, or any Linux box with python3 and the GitHub CLI signed in
# as you (gh auth login). Downloads and uploads about 200 MB; a few minutes. It changes nothing that
# exists: it only creates the new release voice-v1 (not marked Latest).
#
#   curl -fsSL https://raw.githubusercontent.com/grahamdeno/hope/her-voice/scripts/voice_v1/publish_voice_v1.sh | bash
set -euo pipefail
SRC=https://raw.githubusercontent.com/grahamdeno/hope/her-voice/scripts/voice_v1
REPO=grahamdeno/hope-models
WORK="$HOME/voice-v1"
mkdir -p "$WORK"; cd "$WORK"

command -v gh >/dev/null || { echo "Install the GitHub CLI first (https://cli.github.com), then run gh auth login."; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Run gh auth login first."; exit 1; }
if gh release view voice-v1 --repo "$REPO" >/dev/null 2>&1; then
  echo "voice-v1 already exists in $REPO. Nothing to do."; exit 0
fi

curl -fsSL -o build_voice_v1.py "$SRC/build_voice_v1.py"
python3 build_voice_v1.py "$WORK"

echo "Creating release voice-v1 (not marked Latest) and uploading…"
gh release create voice-v1 --repo "$REPO" --target main --latest=false \
  --title "Her voice v1: Kokoro-82M on Core ML (private)" \
  --notes "Kokoro-82M (Apache-2.0, hexgrad/Kokoro-82M) as the kokoro-coreml Core ML runtime bundle (Apache-2.0, mattmireles/kokoro-coreml, Hugging Face commit 034f774), every file checked against that commit's hosted manifest, plus Kokoro's af_bella, af_nicole, af_sarah, af_kore, af_aoede and bf_emma voices from the same commit (synthetic voices, no cloning). voice.json lists each file with size and SHA-256. Used by Hope's Settings > Her voice." \
  assets/*
cd "$HOME"; rm -rf "$WORK"
echo "Done. Tell Claude in the Hope thread that voice-v1 is published."
