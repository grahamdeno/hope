#!/usr/bin/env python3
"""CI only (motion bench): downloads the optional AI video model from the private video-v3 release of
grahamdeno/hope-models into a folder, file by file as listed in video.json, each checked against its
sha256, the way the app installs it, plus the neutral bench picture (bench-picture.png, a still life,
no people). The token is only read from the environment and only sent to api.github.com; nothing is
printed but file names and sizes. Nothing here is cached or uploaded.

    motion_fetch.py <folder>
"""
import hashlib
import json
import os
import subprocess
import sys
import urllib.request

API = "https://api.github.com/repos/grahamdeno/hope-models"


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    folder = sys.argv[1]
    token = os.environ.get("HOPE_MODELS_TOKEN", "")
    if not token:
        sys.exit("No HOPE_MODELS_TOKEN")
    req = urllib.request.Request(f"{API}/releases/tags/video-v3",
                                 headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json"})
    release = json.load(urllib.request.urlopen(req))
    assets = {a["name"]: a["id"] for a in release["assets"]}

    def get(name, target):
        os.makedirs(os.path.dirname(target), exist_ok=True)
        subprocess.run(["curl", "-fsSL", "--retry", "4", "--retry-delay", "5", "-o", target,
                        "-H", f"Authorization: Bearer {token}", "-H", "Accept: application/octet-stream",
                        f"{API}/releases/assets/{assets[name]}"], check=True)

    get("video.json", os.path.join(folder, "video.json"))
    manifest = json.load(open(os.path.join(folder, "video.json")))
    total = 0
    for f in manifest["files"]:
        target = os.path.join(folder, f["path"])
        get(f["asset"], target)
        if os.path.getsize(target) != f["size"] or sha256(target) != f["sha256"]:
            sys.exit(f"checksum mismatch: {f['path']}")
        total += f["size"]
    get("bench-picture.png", os.path.join(folder, "bench-picture.png"))
    print(f"video-v3: {len(manifest['files'])} files, {total / 1e9:.2f} GB, all checked")


main()
