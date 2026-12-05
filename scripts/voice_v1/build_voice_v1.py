#!/usr/bin/env python3
"""Builds the voice-v1 release assets for Hope (her speaking voice) in ./assets.

Kokoro-82M (Apache-2.0, hexgrad) as the kokoro-coreml Core ML runtime bundle (Apache-2.0, mattmireles),
fetched from that project's pinned Hugging Face commit, every file checked against the SHA-256 in its
hosted manifest, plus a few more of Kokoro's own female voices from the same commit. The runtime manifest
gets those voices added (path, size, SHA-256), and voice.json lists every file for the app. Nothing here
is uploaded; publish_voice_v1.sh does that.

Usage: python3 build_voice_v1.py [workdir]
"""
import hashlib
import json
import os
import shutil
import sys
import time
import urllib.parse
import urllib.request

REPO = "mattmireles/kokoro-coreml"
# The commit kokoro-coreml b908ec3 (pinned in Hope.xcodeproj) loads: KokoroHostedModels.revision / manifestSHA256.
REVISION = "034f7741bf938fd6b4b9c75c22bc72cd795f908a"
MANIFEST_SHA256 = "f3abd5811585b8c89f1c15e647409311731b4262da4315242c69f88675bced9d"
# The voices Hope offers (HerVoice.options). af_heart ships in the bundle already.
VOICES = ["af_heart", "af_bella", "af_nicole", "af_sarah", "af_kore", "af_aoede", "bf_emma"]
VOICE_BYTES = 510 * 256 * 4  # little-endian float32, 510 rows x 256
NAME = "Kokoro-82M on Core ML (kokoro-coreml), 7 female voices"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def url(rev, path):
    return f"https://huggingface.co/{REPO}/resolve/{rev}/" + urllib.parse.quote(path)


def fetch(link, target, tries=4):
    os.makedirs(os.path.dirname(target) or ".", exist_ok=True)
    for attempt in range(1, tries + 1):
        try:
            req = urllib.request.Request(link, headers={"User-Agent": "hope-voice-build"})
            with urllib.request.urlopen(req, timeout=120) as r, open(target + ".part", "wb") as out:
                shutil.copyfileobj(r, out, 8 << 20)
            os.replace(target + ".part", target)
            return
        except Exception as e:  # network hiccup: try again
            if attempt == tries:
                raise SystemExit(f"Download failed: {link} ({e})")
            time.sleep(3 * attempt)


def checked(path, size, digest):
    return os.path.exists(path) and os.path.getsize(path) == size and sha256(path) == digest


def main():
    work = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "work")
    bundle = os.path.join(work, "bundle")
    os.makedirs(bundle, exist_ok=True)

    print("1/5 Hosted manifest at the pinned commit…")
    hosted_path = os.path.join(work, "HostedManifest.json")
    fetch(url(REVISION, "HostedManifest.json"), hosted_path)
    if sha256(hosted_path) != MANIFEST_SHA256:
        raise SystemExit("HostedManifest.json doesn't match its pinned SHA-256. Stopping.")
    hosted = json.load(open(hosted_path))
    files = hosted["files"]

    print(f"2/5 Runtime bundle: {len(files)} files, {sum(f['bytes'] for f in files) / 1e6:.0f} MB…")
    for f in files:
        rel = f["path"]
        if rel.startswith("/") or ".." in rel.split("/"):
            raise SystemExit(f"Bad path in hosted manifest: {rel}")
        target = os.path.join(bundle, rel)
        if not checked(target, f["bytes"], f["sha256"]):
            fetch(url(REVISION, rel), target)
            if not checked(target, f["bytes"], f["sha256"]):
                raise SystemExit(f"{rel} doesn't match its SHA-256. Stopping.")

    runtime_path = os.path.join(bundle, "KokoroRuntimeManifest.json")
    if not os.path.exists(runtime_path):
        raise SystemExit("The bundle has no KokoroRuntimeManifest.json. Stopping.")
    runtime = json.load(open(runtime_path))
    have = {v["path"]: v for v in runtime["voices"]}
    if "voices/af_heart.bin" not in have:
        raise SystemExit("The bundle has no af_heart voice. Stopping.")

    print("3/5 Extra voices from the same commit…")
    tree = {}
    try:
        api = f"https://huggingface.co/api/models/{REPO}/tree/{REVISION}/kokoro.js/voices"
        with urllib.request.urlopen(urllib.request.Request(api, headers={"User-Agent": "hope-voice-build"}), timeout=60) as r:
            for entry in json.load(r):
                lfs = entry.get("lfs") or {}
                tree[os.path.basename(entry["path"])] = (entry.get("size"), lfs.get("oid") or lfs.get("sha256"))
    except Exception as e:
        print(f"   (couldn't read the file list: {e}; checking sizes only)")
    # Same format check: the bundle's af_heart must be the very file the voice folder has.
    src_heart = os.path.join(work, "voices-src", "af_heart.bin")
    fetch(url(REVISION, "kokoro.js/voices/af_heart.bin"), src_heart)
    if sha256(src_heart) != have["voices/af_heart.bin"]["sha256"]:
        raise SystemExit("kokoro.js/voices/af_heart.bin differs from the bundle's af_heart.bin, so the formats may differ. Stopping.")
    for voice in VOICES:
        rel = f"voices/{voice}.bin"
        if rel in have:
            continue
        target = os.path.join(bundle, rel)
        fetch(url(REVISION, f"kokoro.js/voices/{voice}.bin"), target)
        size = os.path.getsize(target)
        digest = sha256(target)
        expected_size, expected_sha = tree.get(f"{voice}.bin", (None, None))
        if size != VOICE_BYTES or (expected_size and expected_size != size) or (expected_sha and expected_sha != digest):
            raise SystemExit(f"{voice}.bin doesn't match what Hugging Face lists ({size} bytes). Stopping.")
        runtime["voices"].append({"path": rel, "bytes": size, "sha256": digest})
        print(f"   {voice}: ok")

    print("4/5 Adding the voices to the runtime manifest…")
    runtime["voices"].sort(key=lambda v: v["path"])
    with open(runtime_path, "w") as out:
        json.dump(runtime, out, indent=2)
        out.write("\n")

    print("5/5 Flattening into release assets with voice.json…")
    assets = os.path.join(work, "assets")
    shutil.rmtree(assets, ignore_errors=True)
    os.makedirs(assets)
    listed = []
    for root, _, names in os.walk(bundle):
        for name in sorted(names):
            path = os.path.join(root, name)
            rel = os.path.relpath(path, bundle).replace(os.sep, "/")
            if name.endswith(".part") or name == ".DS_Store":
                continue
            asset = rel.replace("/", "--")
            shutil.copy(path, os.path.join(assets, asset))
            listed.append({"asset": asset, "path": rel, "size": os.path.getsize(path), "sha256": sha256(path)})
    listed.sort(key=lambda f: f["path"])
    if len({f["asset"] for f in listed}) != len(listed):
        raise SystemExit("Two files flatten to the same asset name. Stopping.")
    voices = [v for v in VOICES if any(f["path"] == f"voices/{v}.bin" for f in listed)]
    with open(os.path.join(assets, "voice.json"), "w") as out:
        json.dump({"format": 1, "name": NAME, "voices": voices, "files": listed}, out, indent=2)
    with open(os.path.join(work, "SHA256SUMS"), "w") as out:
        for f in listed:
            out.write(f"{f['sha256']}  {f['asset']}\n")
    total = sum(f["size"] for f in listed)
    print(f"Done: {len(listed)} files, {total / 1e6:.0f} MB, voices: {', '.join(voices)}")


if __name__ == "__main__":
    main()
