#!/usr/bin/env python3
"""CI only (chat benchmark): puts one chat GGUF in a folder, checked against its checksum.

    bench_fetch.py <lexi|stheno-3.2|lunaris-1|draft-llama-3.2-1b> <folder>

Lexi comes from Hugging Face (the app's catalog values, repeated here). The hosted models come in
parts from the chat-v1 release of grahamdeno/hope-models with the HOPE_MODELS_TOKEN secret, are
joined and checked against chat.json, the way the phone does it. The token is only read from the
environment and only sent to api.github.com; nothing is printed but file names and sizes.
Prints the file path last. Nothing here is cached or uploaded.
"""
import hashlib
import json
import os
import subprocess
import sys
import urllib.request

API = "https://api.github.com/repos/grahamdeno/hope-models"
LEXI = ("https://huggingface.co/bartowski/Llama-3.1-8B-Lexi-Uncensored-V2-GGUF/resolve/main/"
        "Llama-3.1-8B-Lexi-Uncensored-V2-IQ4_XS.gguf",
        "Llama-3.1-8B-Lexi-Uncensored-V2-IQ4_XS.gguf",
        "b7dc7ca8e50fce1d7541873ec066b0e528f1d7590e37b9f5f3a173219c81927a")


def curl(url, target, headers=()):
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


def main(which, folder):
    os.makedirs(folder, exist_ok=True)
    if which == "lexi":
        url, name, digest = LEXI
        target = os.path.join(folder, name)
        curl(url, target)
        if sha256(target) != digest:
            sys.exit(f"{name} didn't match its checksum")
        print(target)
        return
    token = os.environ.get("HOPE_MODELS_TOKEN", "")
    if not token:
        sys.exit("No HOPE_MODELS_TOKEN")
    req = urllib.request.Request(f"{API}/releases/tags/chat-v1",
                                 headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json"})
    assets = {a["name"]: a["id"] for a in json.load(urllib.request.urlopen(req))["assets"]}
    auth = f"Authorization: Bearer {token}"

    def fetch(name, target):
        curl(f"{API}/releases/assets/{assets[name]}", target, [auth, "Accept: application/octet-stream"])

    fetch("chat.json", os.path.join(folder, "chat.json"))
    model = next(m for m in json.load(open(os.path.join(folder, "chat.json")))["models"] if m["id"] == which)
    target = os.path.join(folder, model["fileName"])
    with open(target, "wb") as out:
        for part in model["parts"]:
            part_path = os.path.join(folder, part["asset"])
            fetch(part["asset"], part_path)
            if os.path.getsize(part_path) != part["size"] or sha256(part_path) != part["sha256"]:
                sys.exit(f"{part['asset']} didn't match its checksum")
            with open(part_path, "rb") as f:
                for chunk in iter(lambda: f.read(8 << 20), b""):
                    out.write(chunk)
            os.remove(part_path)
    if sha256(target) != model["sha256"]:
        sys.exit(f"{model['fileName']} didn't match its checksum")
    print(f"{model['fileName']}: {os.path.getsize(target)} bytes", file=sys.stderr)
    print(target)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
