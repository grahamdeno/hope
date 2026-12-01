#!/usr/bin/env python3
"""CI only (image smoke test): puts one photo model in a folder the way the app installs it.

    smoke_fetch.py <kind> <folder> [release tag]

Public models (sd15, sdxl, wai17) come file by file from Hugging Face, using the app's own catalog
(printed by ImageSmoke). The private model comes from the latest release of grahamdeno/hope-models
(or the given tag) with the HOPE_MODELS_TOKEN secret, is checked against its manifest, and its
Core ML packages are compiled with coremlcompiler, as the phone does. The token is only read from
the environment and only sent to api.github.com; nothing is printed but file names and sizes.
Nothing here is cached or uploaded.
"""
import hashlib
import json
import os
import subprocess
import sys
import urllib.request

HF = "https://huggingface.co"
API = "https://api.github.com/repos/grahamdeno/hope-models"


def curl(url, target, headers=()):
    os.makedirs(os.path.dirname(target), exist_ok=True)
    cmd = ["curl", "-fsSL", "--retry", "4", "--retry-delay", "5", "-o", target]
    for h in headers:
        cmd += ["-H", h]
    subprocess.run(cmd + [url], check=True)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def public(kind, folder, tool):
    lines = subprocess.run([tool, "files", kind], check=True, capture_output=True, text=True).stdout.splitlines()
    for line in lines:
        repo, remote, local = line.split("\t")
        curl(f"{HF}/{repo}/resolve/main/{remote}", os.path.join(folder, local))
    print(f"{kind}: {len(lines)} files")


def private(folder, tag):
    token = os.environ.get("HOPE_MODELS_TOKEN", "")
    if not token:
        print("No HOPE_MODELS_TOKEN: skipping the private model.")
        return False
    auth = f"Authorization: Bearer {token}"
    req = urllib.request.Request(f"{API}/releases/{'latest' if tag == 'latest' else 'tags/' + tag}",
                                 headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json"})
    release = json.load(urllib.request.urlopen(req))
    assets = {a["name"]: a["id"] for a in release["assets"]}
    print(f"private release: {release['tag_name']} ({len(assets)} assets)")
    staging = folder + "-staging"

    def fetch(name, target):
        # curl drops the Authorization header when GitHub redirects to its storage host.
        curl(f"{API}/releases/assets/{assets[name]}", target, [auth, "Accept: application/octet-stream"])

    fetch("manifest.json", os.path.join(staging, "manifest.json"))
    manifest = json.load(open(os.path.join(staging, "manifest.json")))
    only = os.environ.get("SMOKE_ONLY", "")
    files = [f for f in manifest["files"] if not only or f["path"].startswith(only + ".")]
    for f in files:
        base = staging if ".mlpackage/" in f["path"] else folder
        target = os.path.join(base, f["path"])
        fetch(f["asset"], target)
        if sha256(target) != f["sha256"]:
            sys.exit(f"{f['asset']} didn't match its checksum")
    packages = sorted({f["path"].split("/")[0] for f in files if f["path"].split("/")[0].endswith(".mlpackage")})
    for p in packages:
        subprocess.run(["xcrun", "coremlcompiler", "compile", os.path.join(staging, p), folder], check=True,
                       stdout=subprocess.DEVNULL)
        print(f"compiled {p}")
    open(os.path.join(folder, ".ready"), "w").close()
    return True


if __name__ == "__main__":
    kind, folder = sys.argv[1], sys.argv[2]
    os.makedirs(folder, exist_ok=True)
    if kind == "private":
        ok = private(folder, sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else "latest")
        if not ok and "GITHUB_OUTPUT" in os.environ:
            open(os.environ["GITHUB_OUTPUT"], "a").write("skip=true\n")
    else:
        public(kind, folder, os.environ.get("IMAGESMOKE", "Tools/ImageSmoke/.build/release/ImageSmoke"))
