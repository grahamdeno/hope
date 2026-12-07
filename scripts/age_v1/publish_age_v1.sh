#!/bin/bash
# Converts InsightFace's genderage face age model (buffalo_l) to Core ML and publishes it as the age-v1
# release in grahamdeno/hope-models (not marked Latest). Changes nothing else. Used by Hope's adult check
# as its fast first look (no big model load).
#
# Easiest: a Codespace on hope-models, in a browser, then paste:
#   gh api -H "Accept: application/vnd.github.raw" "repos/grahamdeno/hope/contents/scripts/age_v1/publish_age_v1.sh?ref=director-tf" | bash
# About 5 minutes; downloads about 300 MB (the buffalo_l zip) and the Python packages.
set -euo pipefail
REPO=grahamdeno/hope-models
REF=${REF:-director-tf}
WORK="$HOME/age-v1"
rm -rf "$WORK"; mkdir -p "$WORK"; cd "$WORK"

echo "1/4 Installing the converter (Python 3.12, PyTorch 2.7.0 for CPU, coremltools 9.0, onnx2torch)…"
if ! command -v uv >/dev/null; then
  curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null
  export PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"
fi
uv venv -q -p 3.12 venv
. venv/bin/activate
uv pip install -q torch==2.7.0 --index-url https://download.pytorch.org/whl/cpu
uv pip install -q coremltools==9.0 numpy onnx onnx2torch onnxruntime
python -c "import coremltools.libmilstoragepython" || { echo "coremltools is missing its native part."; exit 1; }

echo "2/4 Downloading InsightFace buffalo_l and checking it…"
curl -fsSL -o buffalo_l.zip https://github.com/deepinsight/insightface/releases/download/v0.7/buffalo_l.zip
echo "80ffe37d8a5940d59a7384c201a2a38d4741f2f3c51eef46ebb28218a7b0ca2f  buffalo_l.zip" | sha256sum -c -
unzip -q -o buffalo_l.zip genderage.onnx
echo "4fde69b1c810857b88c64a335084f1c3fe8f01246c9a191b48c7bb756d6652fb  genderage.onnx" | sha256sum -c -
gh api -H "Accept: application/vnd.github.raw" "repos/grahamdeno/hope/contents/scripts/age_v1/convert_age.py?ref=$REF" > convert_age.py

echo "3/4 Converting to Core ML…"
python convert_age.py genderage.onnx Age.mlpackage 2>&1 | grep -E "diff|saved|Error|error" || true
[ -f Age.mlpackage/Manifest.json ] || { echo "Conversion failed."; exit 1; }

mkdir -p assets
python - <<'PY'
import hashlib, json, os, shutil
files = []
for root, _, names in os.walk("Age.mlpackage"):
    for name in sorted(names):
        path = os.path.join(root, name)
        asset = path.replace("/", "--")
        shutil.copy(path, os.path.join("assets", asset))
        files.append({"asset": asset, "path": path, "size": os.path.getsize(path),
                      "sha256": hashlib.sha256(open(path, "rb").read()).hexdigest()})
json.dump({"format": 1, "name": "InsightFace genderage (buffalo_l), Core ML, 96 px face", "side": 96,
           "files": files}, open("assets/age.json", "w"), indent=2)
print("files:", len(files))
PY

echo "4/4 Creating release age-v1 (not marked Latest)…"
gh release create age-v1 --repo "$REPO" --target main --latest=false \
  --title "Adult check face age model v1 (private)" \
  --notes "InsightFace genderage from buffalo_l (non-commercial research license; Hope is personal and never released), converted to Core ML: 96 x 96 RGB face crop in, [female, male, age/100] out, fp32, iOS 17. Hope's adult check uses it as a fast first look before the vision model. age.json lists each file with size and SHA-256." \
  assets/*
cd "$HOME"; rm -rf "$WORK"
echo "Done. Tell Claude in the Hope thread that age-v1 is published."
