#!/usr/bin/env python3
"""Checks Hope's on-device promise in CI.

- Network APIs appear only in App/ModelStore.swift (the one-time model download) and
  App/PrivateModel.swift (the one-time download of his private model from his own private GitHub
  release). Web URLs only point at huggingface.co in the model catalog and api.github.com in
  App/PrivateModel.swift. App/LinkImageDownload.swift fetches a GIF or image from a link he types (or a Reddit
  post's public JSON and its media), only when he taps Download, and holds no URL literals.
  App/FoundMediaFetch.swift fetches the media in a link he shares to Hope (Share > Hope, or a link he pastes in
  the chat and confirms): a Reddit post (and the page a link post points at when Reddit only has a still), an X
  post's public embed answer, a RedGIFs clip (its public API, guest token, no account), or a page's shared image or
  video tags or a direct file; only for that link, saved inside the app only, and it holds no URL literals.
  It also pulls the newest clips and photos of what he follows (Found > Following, his request): RedGIFs creators and
  tags through the same public API and guest token, subreddits and Reddit users through Reddit's keyless public
  listing, and gallery pages he adds by link (that page and its pictures); App/Following.swift schedules it and
  makes no network calls itself.
- The Share extension (ShareExtension/) makes no network calls: it only leaves the shared link or file in the
  App Group inbox for the app.
- Weather (opt-in, off by default): WeatherKit and location appear only in App/WorldContextCenter.swift, and
  the location it hands to WeatherService is always rounded with WorldContext.coarse (about 11 km). Nothing
  else (no chat text, photos or calendar) is sent.
- Capitals games (opt-in, off by default): App/HockeyFeed.swift does one plain GET of the team's public
  schedule from api-web.nhle.com (ephemeral session, no cookies, size-capped); nothing about him is sent.
- Public feeds (each opt-in, off by default): App/PublicFeeds.swift reads US public holidays (Nager.Date), Wikipedia's
  on-this-day events, Open-Meteo air quality for a location already rounded to ~11 km, and Open Library search (only
  the words he types) and covers. Plain GETs, ephemeral session, size-capped.
- Read links I send (opt-in, off by default): App/LinkReader.swift fetches only the one web page he sends her
  (+ > Link, or Share > Hope on a page with no media), https only, ephemeral session, no cookies, size-capped; it
  holds no URL literals and sends nothing about him.
- Add from link (Library, or Share > Hope > Add to her library): App/StoryLinkFetch.swift fetches only the pages of
  the one story he adds (page 2, 3 ...), only when he taps Add, https only, ephemeral session, no cookies,
  size-capped, no web view; it holds no URL literals and sends nothing about him. When the link is a comic gallery,
  App/ComicLinkFetch.swift downloads only that gallery's page pictures the same way (the gallery page as Referer),
  kept only inside the app.
- Deeper thinking (his request, 2026-12-10; the one cloud model, opt-in by saving his own Anthropic API key):
  App/ThinkingCloudClient.swift posts only thoughtful talk-mode turns to api.anthropic.com. What goes out is built
  only by HopeCore ThinkingCloud.systemPrompt and ThinkingCloud.turns (no intimate, family or Never-mention lines;
  no memories, photos, calendar, health or location). When he holds Thoughtful talk on, only the turns said since
  he turned it on go (ThinkingCloud.sessionTurns), unscreened except ChildrenGuard.blocksText.
- No notifications of any kind (his call, 2026-12-18), analytics, tracking, web views or cloud SDKs.
  App/Initiative.swift may touch the notification center only to remove what older builds scheduled;
  it never asks for permission and never schedules one.
- Hosted chat models and photo shape packs come from the same private release repository, through
  App/PrivateModel.swift.
- The encrypted backup (App/Backup.swift) is only written to a temporary file handed to the Files
  sheet; no network.
- The only remote packages are tattn/LocalLLMClient, apple/ml-stable-diffusion, mattmireles/kokoro-coreml
  (her voice, Kokoro on Core ML) and ml-explore/mlx-swift (already inside kokoro-coreml; listed directly only so
  Hope can keep MLX on the CPU), each pinned to a commit. kokoro-coreml has its own Hugging Face downloader;
  Hope never calls it (the guard refuses it): her voice comes from his private release through
  App/PrivateModel.swift and is loaded only from its folder.
- Chatterbox, her prepared-audio reading voice (iliasaz/chatterbox-coreml, pinned to a commit; its own
  iliasaz/ruaccent-coreml and iliasaz/perth-coreml come in through it): its files come from Hugging Face only through
  App/ChatterboxVoice.swift, once, when he taps Download. The package's own downloaders are refused.
- No model files, and testflight.yml runs only by hand.
- No GitHub tokens in the repository: App/ModelsTokenSeed.swift keeps its arrays empty (the
  TestFlight workflow fills them at build time from an Actions secret).

Run with --self-test to check the guard itself.
"""
import os
import re
import sys
import tempfile

NETWORK_ALLOWED = {"App/ModelStore.swift", "App/PrivateModel.swift", "App/LinkImageDownload.swift", "App/FoundMediaFetch.swift", "App/HockeyFeed.swift", "App/PublicFeeds.swift", "App/GutenbergFetch.swift", "App/LinkReader.swift", "App/StoryLinkFetch.swift", "App/ComicLinkFetch.swift", "App/ChatterboxVoice.swift", "App/ThinkingCloudClient.swift"}
ALLOWED_PACKAGES = ["https://github.com/tattn/LocalLLMClient", "https://github.com/apple/ml-stable-diffusion", "https://github.com/mattmireles/kokoro-coreml", "https://github.com/ml-explore/mlx-swift", "https://github.com/iliasaz/chatterbox-coreml"]
URL_ALLOWED = {
    "Packages/HopeCore/Sources/HopeCore/ModelChoice.swift": {"huggingface.co"},
    "App/PrivateModel.swift": {"api.github.com"},
    # Deeper thinking (his request): thoughtful turns to the Anthropic Messages API with his own key.
    "Packages/HopeCore/Sources/HopeCore/ThinkingCloud.swift": {"api.anthropic.com"},
    # Chatterbox, her prepared-audio reading voice: its files from Hugging Face, once, when he taps Download.
    "App/ChatterboxVoice.swift": {"huggingface.co"},
    # Capitals games (opt-in): the NHL's public schedule API, and nhl.com for the highlights link he taps.
    "App/HockeyFeed.swift": {"api-web.nhle.com", "www.nhl.com"},
    # Opt-in public feeds: holidays, on this day, air quality (rounded location), book search and covers.
    # Classics he searches for in the Literature shelf: Gutendex search and the book's text.
    "App/GutenbergFetch.swift": {"gutendex.com"},
    "App/PublicFeeds.swift": {"date.nager.at", "en.wikipedia.org", "air-quality-api.open-meteo.com", "openlibrary.org", "covers.openlibrary.org"},
    # CI-only image smoke test: its one package, the app's pinned ml-stable-diffusion.
    "Tools/ImageSmoke/Package.swift": {"github.com"},
    # CI-only motion bench: its one package, the app's pinned ml-stable-diffusion.
    "Tools/MotionBench/Package.swift": {"github.com"},
    # CI-only chat benchmark: its one package, the app's pinned LocalLLMClient.
    "Tools/ChatBench/Package.swift": {"github.com"},
}
CLOUD_CLIENT = "App/ThinkingCloudClient.swift"
SMOKE_PACKAGE = "Tools/ImageSmoke/Package.swift"
MOTION_PACKAGE = "Tools/MotionBench/Package.swift"
BENCH_PACKAGE = "Tools/ChatBench/Package.swift"

CHATTERBOX_DOWNLOADER = re.compile(r"ModelRepository\.download|RuAccentStress\.makeOrFallback|PerthWatermark\.makeOrFallback|HubApi\b")
KOKORO_DOWNLOADER = re.compile(r"resources:\s*\.huggingFace\(|KokoroResourceProvider\.huggingFace|KokoroDownloadedModelStore|KokoroHostedModels")
NETWORK = re.compile(r"\b(URLSession|URLRequest|NWConnection|NWPathMonitor|CFNetwork|dataTask|uploadTask|WKWebView|SFSafariViewController)\b")
WEB_URL = re.compile(r"https?://([A-Za-z0-9.-]+)")
BANNED_IMPORTS = re.compile(
    r"^\s*import\s+(UserNotifications|WebKit|SafariServices|CloudKit|FirebaseCore|Firebase\w*|Amplitude|Mixpanel|Sentry|AppTrackingTransparency|AdSupport|StoreKit)\b",
    re.M,
)
BANNED_CALLS = re.compile(r"\b(UNUserNotificationCenter|registerForRemoteNotifications|CKContainer|NSUbiquitous)\b")
NOTIFICATION_CLEANUP_ALLOWED = {"App/Initiative.swift"}
NOTIFICATION_POSTING = re.compile(
    r"\b(requestAuthorization|UNMutableNotificationContent|UNNotificationRequest|UN\w*NotificationTrigger|UNNotificationAction|UNNotificationCategory)\b"
    r"|\.add\s*\("
)
WEATHER_ALLOWED = {"App/WorldContextCenter.swift"}
WEATHER = re.compile(r"^\s*import\s+(WeatherKit|CoreLocation)\b|\b(WeatherService|CLLocationManager)\b", re.M)
REMOTE_NOTIFICATIONS = re.compile(r"\b(registerForRemoteNotifications|CKContainer|NSUbiquitous|UNNotificationServiceExtension)\b")


def swift_files(root):
    for base, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if not d.startswith(".") and d not in ("build", "DerivedData")]
        for name in files:
            if name.endswith(".swift"):
                path = os.path.join(base, name)
                yield os.path.relpath(path, root).replace(os.sep, "/"), path


def check(root):
    problems = []
    for rel, path in swift_files(root):
        if rel.startswith("Packages/HopeCore/Tests/"):
            continue
        text = open(path, encoding="utf-8").read()
        if "SFSpeech" in text and "RecognitionRequest" in text and "requiresOnDeviceRecognition = true" not in text:
            problems.append(f"{rel}: speech recognition must set requiresOnDeviceRecognition = true")
        if WEATHER.search(text):
            if rel not in WEATHER_ALLOWED:
                problems.append(f"{rel}: weather or location API outside App/WorldContextCenter.swift")
            elif "WorldContext.coarse(" not in text:
                problems.append(f"{rel}: the location sent for weather must be rounded with WorldContext.coarse")
        if CHATTERBOX_DOWNLOADER.search(text):
            problems.append(f"{rel}: Chatterbox is loaded only from its folder, never the package's own downloaders")
        if KOKORO_DOWNLOADER.search(text):
            problems.append(f"{rel}: her voice is loaded only from its folder, never kokoro-coreml's own downloader")
        if rel == CLOUD_CLIENT and not all(call in text for call in ("ThinkingCloud.turns(", "ThinkingCloud.systemPrompt(")):
            problems.append(f"{rel}: what goes to Claude must pass ThinkingCloud.turns and ThinkingCloud.systemPrompt")
        if NETWORK.search(text) and rel not in NETWORK_ALLOWED:
            problems.append(f"{rel}: network API outside the model download")
        for host in WEB_URL.findall(text):
            if host not in URL_ALLOWED.get(rel, set()):
                problems.append(f"{rel}: web URL to {host}")
        if rel in NOTIFICATION_CLEANUP_ALLOWED:
            imports = BANNED_IMPORTS.findall(text)
            if any(name != "UserNotifications" for name in imports):
                problems.append(f"{rel}: banned import")
            if REMOTE_NOTIFICATIONS.search(text):
                problems.append(f"{rel}: push notifications or cloud API")
            if NOTIFICATION_POSTING.search(text):
                problems.append(f"{rel}: Hope posts no notifications; this file may only remove old ones")
        else:
            if BANNED_IMPORTS.search(text):
                problems.append(f"{rel}: banned import")
            if BANNED_CALLS.search(text):
                problems.append(f"{rel}: notifications or cloud API")

    pbx = os.path.join(root, "Hope.xcodeproj", "project.pbxproj")
    if os.path.exists(pbx):
        text = open(pbx, encoding="utf-8").read()
        remotes = re.findall(r'repositoryURL = "([^"]+)"', text)
        if sorted(remotes) != sorted(ALLOWED_PACKAGES):
            problems.append(f"project.pbxproj: remote packages must be {ALLOWED_PACKAGES}, found {remotes}")
        pinned = re.findall(r"kind = revision;\s*revision = [0-9a-f]{40};", text)
        for smoke_rel in (SMOKE_PACKAGE, MOTION_PACKAGE):
          smoke = os.path.join(root, smoke_rel)
          if os.path.exists(smoke):
            # The smoke test (and the motion bench) must run the very pipeline commit the app ships.
            app_rev = re.search(r'ml-stable-diffusion";\s*requirement = \{\s*kind = revision;\s*revision = ([0-9a-f]{40});', text)
            smoke_text = open(smoke, encoding="utf-8").read()
            smoke_urls = re.findall(r'url: "([^"]+)"', smoke_text)
            smoke_rev = re.search(r'ml-stable-diffusion", revision: "([0-9a-f]{40})"', smoke_text)
            if smoke_urls != ["https://github.com/apple/ml-stable-diffusion"] or not app_rev or not smoke_rev \
                    or app_rev.group(1) != smoke_rev.group(1):
                problems.append(f"{smoke_rel}: must use only ml-stable-diffusion, pinned to the app's commit")
        bench = os.path.join(root, BENCH_PACKAGE)
        if os.path.exists(bench):
            # The benchmark must time the very llama.cpp commit the app ships.
            app_llm = re.search(r'LocalLLMClient";\s*requirement = \{\s*kind = revision;\s*revision = ([0-9a-f]{40});', text)
            bench_text = open(bench, encoding="utf-8").read()
            bench_urls = re.findall(r'url: "([^"]+)"', bench_text)
            bench_rev = re.search(r'LocalLLMClient", revision: "([0-9a-f]{40})"', bench_text)
            if bench_urls != ["https://github.com/tattn/LocalLLMClient"] or not app_llm or not bench_rev \
                    or app_llm.group(1) != bench_rev.group(1):
                problems.append(f"{BENCH_PACKAGE}: must use only LocalLLMClient, pinned to the app's commit")
        if len(pinned) != len(remotes) or re.search(r"kind = (upToNext|exact|branch|range)", text):
            problems.append("project.pbxproj: every remote package must be pinned to a commit")
    else:
        problems.append("Hope.xcodeproj/project.pbxproj is missing")

    for base, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for name in files:
            rel = os.path.relpath(os.path.join(base, name), root).replace(os.sep, "/")
            if name.lower().endswith((".gguf", ".safetensors", ".bin", ".mlmodelc", ".mlpackage")):
                problems.append(f"{rel}: model files are never committed")
            if name.lower().endswith((".png", ".jpg", ".jpeg", ".heic", ".webp", ".gif")) and not rel.startswith("App/Assets.xcassets/AppIcon.appiconset/"):
                problems.append(f"{rel}: no images in the repo besides the app icon")

    tf = os.path.join(root, ".github", "workflows", "testflight.yml")
    if os.path.exists(tf):
        text = open(tf, encoding="utf-8").read()
        on_block = re.search(r"^on:\s*\n((?:[ \t]+.*\n)+)", text, re.M)
        triggers = re.findall(r"^  (\w+):", on_block.group(1), re.M) if on_block else []
        if triggers != ["workflow_dispatch"]:
            problems.append(f"testflight.yml: must be workflow_dispatch only, found {triggers}")

    seed = os.path.join(root, "App", "ModelsTokenSeed.swift")
    if os.path.exists(seed):
        text = open(seed, encoding="utf-8").read()
        for name in ("key", "bytes"):
            if f"static let {name}: [UInt8] = []" not in text:
                problems.append(f"App/ModelsTokenSeed.swift: {name} must stay empty in the repo")
    token_pattern = re.compile(r"\b(github_pat_[A-Za-z0-9_]{20,}|gh[pousr]_[A-Za-z0-9]{30,})")
    for base, dirs, files in os.walk(root):
        dirs[:] = [d for d in dirs if d not in (".git", "build", "DerivedData")]
        for name in files:
            path = os.path.join(base, name)
            try:
                text = open(path, encoding="utf-8").read()
            except (UnicodeDecodeError, OSError):
                continue
            if token_pattern.search(text):
                rel = os.path.relpath(path, root).replace(os.sep, "/")
                problems.append(f"{rel}: looks like a GitHub token")
    return problems


def self_test():
    with tempfile.TemporaryDirectory() as tmp:
        os.makedirs(os.path.join(tmp, "App"))
        os.makedirs(os.path.join(tmp, "Hope.xcodeproj"))
        os.makedirs(os.path.join(tmp, ".github", "workflows"))
        open(os.path.join(tmp, "Hope.xcodeproj", "project.pbxproj"), "w").write(
            "".join(
                f'repositoryURL = "{u}";\n requirement = {{ kind = revision;\n revision = ' + "a" * 40 + "; };\n"
                for u in ALLOWED_PACKAGES
            )
        )
        open(os.path.join(tmp, ".github", "workflows", "testflight.yml"), "w").write("on:\n  workflow_dispatch:\n")
        open(os.path.join(tmp, "App", "Good.swift"), "w").write("import SwiftUI\n")
        assert check(tmp) == [], check(tmp)
        open(os.path.join(tmp, "App", "Bad.swift"), "w").write(
            'import UserNotifications\nlet s = URLSession.shared\nlet u = "https://example.com"\n'
        )
        open(os.path.join(tmp, "App", "Mic.swift"), "w").write(
            "import Speech\nlet r = SFSpeechAudioBufferRecognitionRequest()\n"
        )
        open(os.path.join(tmp, "App", "Sky.swift"), "w").write("import WeatherKit\nlet w = WeatherService.shared\n")
        open(os.path.join(tmp, "App", "Voice.swift"), "w").write("let t = try await KokoroTTS.load(resources: .huggingFace())\n")
        open(os.path.join(tmp, "App", "Reader.swift"), "w").write("let d = try await ModelRepository.download(repoId: r)\n")
        problems = check(tmp)
        assert any("kokoro-coreml's own downloader" in p for p in problems), problems
        assert any("the package's own downloaders" in p for p in problems), problems
        assert any("weather or location API" in p for p in problems), problems
        assert any("requiresOnDeviceRecognition" in p for p in problems), problems
        assert any("network API" in p for p in problems), problems
        assert any("web URL" in p for p in problems), problems
        assert any("banned import" in p for p in problems), problems
        open(os.path.join(tmp, "App", "Initiative.swift"), "w").write(
            "import UserNotifications\nUNUserNotificationCenter.current().removeAllPendingNotificationRequests()\n"
        )
        assert not any("Initiative.swift" in p for p in check(tmp)), check(tmp)
        open(os.path.join(tmp, "App", "Initiative.swift"), "w").write(
            "import UserNotifications\nlet c = UNMutableNotificationContent()\n"
        )
        assert any("posts no notifications" in p for p in check(tmp)), check(tmp)
        os.remove(os.path.join(tmp, "App", "Initiative.swift"))
        open(os.path.join(tmp, ".github", "workflows", "testflight.yml"), "w").write(
            "on:\n  workflow_dispatch:\n  push:\n"
        )
        assert any("testflight.yml" in p for p in check(tmp))
    print("Guard self-test passed.")


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        self_test()
        sys.exit(0)
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    found = check(root)
    for p in found:
        print("FAIL", p)
    if found:
        sys.exit(1)
    print("On-device promise holds.")
