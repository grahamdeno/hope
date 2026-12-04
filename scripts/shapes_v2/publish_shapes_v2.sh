#!/bin/bash
# Builds and publishes the shapes-v2 release in grahamdeno/hope-models: her character model's
# portrait and landscape packs, matching illustrated-v2-premium-e06.
#
# Run on any Mac, Linux box or Runpod pod with the GitHub CLI signed in as you (gh auth login).
# Needs about 8 GB free disk. Downloads about 2.6 GB and uploads about 4.5 GB.
# It changes nothing that exists: it only creates the new release shapes-v2 (not marked Latest).
#
# Easiest (a Codespace on hope-models, in a browser):
#   curl -fsSL https://raw.githubusercontent.com/grahamdeno/hope/character-shapes-v2/scripts/shapes_v2/publish_shapes_v2.sh | bash
# It fetches shapes.json, SHA256SUMS and release-notes.md from the same folder when they're not next to it.
set -euo pipefail
SRC=https://raw.githubusercontent.com/grahamdeno/hope/character-shapes-v2/scripts/shapes_v2
HERE="$HOME/shapes-v2"
mkdir -p "$HERE"
for f in shapes.json SHA256SUMS release-notes.md; do
  [ -s "$HERE/$f" ] || curl -fsSL "$SRC/$f" -o "$HERE/$f"
done
REPO=grahamdeno/hope-models
WORK="$HERE/work"
mkdir -p "$WORK"
cd "$WORK"

dl() { # tag asset output
  gh release download "$1" --repo "$REPO" --pattern "$2" --output "$3" --clobber
}

echo "1/4 Downloading the current model's UNet weights (premium-e06)…"
dl illustrated-v2-premium-e06 UnetChunk1.weight.bin sq.UnetChunk1.weight.bin
dl illustrated-v2-premium-e06 UnetChunk2.weight.bin sq.UnetChunk2.weight.bin

echo "2/4 Downloading the portrait and landscape shape programs and VAE from shapes-v1…"
for shape in portrait landscape; do
  for part in UnetChunk1 UnetChunk2 VAEDecoder VAEEncoder; do
    dl shapes-v1 "character-$shape.$part.Manifest.json" "character-$shape.$part.Manifest.json"
    dl shapes-v1 "character-$shape.$part.Data.com.apple.CoreML.model.mlmodel" "character-$shape.$part.Data.com.apple.CoreML.model.mlmodel"
  done
  for part in VAEDecoder VAEEncoder; do
    dl shapes-v1 "character-$shape.$part.Data.com.apple.CoreML.weights.weight.bin" "character-$shape.$part.Data.com.apple.CoreML.weights.weight.bin"
  done
  cp sq.UnetChunk1.weight.bin "character-$shape.UnetChunk1.Data.com.apple.CoreML.weights.weight.bin"
  cp sq.UnetChunk2.weight.bin "character-$shape.UnetChunk2.Data.com.apple.CoreML.weights.weight.bin"
done
rm -f sq.UnetChunk1.weight.bin sq.UnetChunk2.weight.bin
cp "$HERE/shapes.json" shapes.json

echo "3/4 Checking every file against SHA256SUMS…"
if command -v sha256sum >/dev/null; then sha256sum -c "$HERE/SHA256SUMS"; else shasum -a 256 -c "$HERE/SHA256SUMS"; fi

echo "4/4 Creating release shapes-v2 and uploading (not marked Latest)…"
gh release create shapes-v2 --repo "$REPO" --target main --latest=false \
  --title "Photo shape packs v2: character, matches premium-e06 (private)" \
  --notes-file "$HERE/release-notes.md" \
  shapes.json character-*
rm -rf "$WORK"
echo "Done. Tell Claude in the Hope thread that shapes-v2 is published."
