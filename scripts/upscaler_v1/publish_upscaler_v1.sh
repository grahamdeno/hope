#!/bin/bash
# Converts Real-ESRGAN x4plus anime 6B (BSD-3-Clause, xinntao/Real-ESRGAN) to Core ML and publishes
# it as the upscaler-v1 release in grahamdeno/hope-models (not marked Latest). Changes nothing else.
#
# Easiest: a Codespace on hope-models, in a browser, then paste:
#   curl -fsSL https://raw.githubusercontent.com/grahamdeno/hope/photo-upscaler/scripts/upscaler_v1/publish_upscaler_v1.sh | bash
# About 5 minutes; Python 3.12 + torch 2.7.0 (CPU) + coremltools 9.0, the set this conversion was tested with; downloads about 250 MB of Python packages and an 18 MB weights file.
set -euo pipefail
SRC=https://raw.githubusercontent.com/grahamdeno/hope/photo-upscaler/scripts/upscaler_v1
REPO=grahamdeno/hope-models
WORK="$HOME/upscaler-v1"
rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK"

echo "1/4 Installing the converter (Python 3.12, PyTorch 2.7.0 for CPU, coremltools 9.0)…"
# coremltools' native parts only exist for some Python versions, so use a Python 3.12 made by uv.
if ! command -v uv >/dev/null; then
  curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null
  export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
fi
uv venv -q -p 3.12 venv
. venv/bin/activate
uv pip install -q torch==2.7.0 --index-url https://download.pytorch.org/whl/cpu
uv pip install -q coremltools==9.0 numpy
python -c "import coremltools.libmilstoragepython" || { echo "coremltools is missing its native part."; exit 1; }

echo "2/4 Downloading the Real-ESRGAN anime weights and checking them…"
curl -fsSL -o anime6b.pth https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth
echo "f872d837d3c90ed2e05227bed711af5671a6fd1c9f7d7e91c911a61f155e99da  anime6b.pth" | sha256sum -c -
curl -fsSL -o convert_esr.py "$SRC/convert_esr.py"

echo "3/4 Converting to Core ML…"
python convert_esr.py anime6b.pth Upscaler.mlpackage 2>&1 | grep -E "torch ok|saved|Error|error" || true
[ -f Upscaler.mlpackage/Manifest.json ] || { echo "Conversion failed."; exit 1; }

# Flatten the package into release assets and write upscaler.json (path, size, SHA-256 per file).
mkdir -p assets
python - <<'PY'
import hashlib, json, os, shutil
files = []
for root, _, names in os.walk("Upscaler.mlpackage"):
    for name in sorted(names):
        path = os.path.join(root, name)
        asset = path.replace("/", "--")
        shutil.copy(path, os.path.join("assets", asset))
        files.append({"asset": asset, "path": path, "size": os.path.getsize(path),
                      "sha256": hashlib.sha256(open(path, "rb").read()).hexdigest()})
json.dump({"format": 1, "name": "Real-ESRGAN x4plus anime 6B, Core ML, 256 px tiles", "tile": 256, "scale": 4,
           "files": files}, open("assets/upscaler.json", "w"), indent=2)
print("files:", len(files))
PY

echo "4/4 Creating release upscaler-v1 (not marked Latest)…"
gh release create upscaler-v1 --repo "$REPO" --target main --latest=false \
  --title "Photo upscaler v1: Real-ESRGAN anime 6B, Core ML (private)" \
  --notes "Real-ESRGAN x4plus anime 6B (BSD-3-Clause, xinntao/Real-ESRGAN), converted to Core ML: 256 x 256 RGB tile in, 1024 x 1024 out, fp16, iOS 17. Used by Hope's Sharper photos setting after the photo model is done. upscaler.json lists each file with size and SHA-256." \
  assets/*
cd "$HOME"; rm -rf "$WORK"
echo "Done. Tell Claude in the Hope thread that upscaler-v1 is published."
