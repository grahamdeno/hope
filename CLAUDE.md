# Hope

A personal iPhone app for Graham only. It is never released. Everything runs on the device.

## Uploads and deploys in this repo

Anything below uploads a build or changes something live. Check this list before every merge, push or workflow run.

| Trigger | What it does | Go-ahead needed |
|---|---|---|
| Running `.github/workflows/testflight.yml` (manual run only, `workflow_dispatch`) | Archives the iPhone app, signs it with the one saved Apple Development certificate ("Apple Development: Created via API (D4LY2W8ZB5)", ID `MUZ538D9PK`, secret `BUILD_CERT_P12`, expires 30 Nov 2027; it does not create a development certificate while that one is valid, and fails if the app was signed with any other), and uploads it to TestFlight for the Hope app record (bundle id `com.grahamdeno.hope`). Internal testing only. Does not add external testers, submit for Beta App Review or App Review, or release | Test build only |

Everything not listed here uploads and deploys nothing. If you find a trigger that isn't listed, stop and add it.

- `.github/workflows/ci.yml` runs on every pull request and every push to `main`. It runs the privacy guard, the
  core tests (`Packages/HopeCore`) and compiles the iPhone app for the Simulator. It archives nothing, uploads
  nothing and writes nothing to App Store Connect.
- `.github/workflows/image-smoke.yml` runs on pull requests that touch the image engine, the image model catalog,
  the shape code, `Tools/ImageSmoke/**`, `scripts/smoke_fetch.py` or the workflow, and by hand. On Mac runners it
  downloads each photo model (and his private model and the portrait and landscape packs from the private
  `grahamdeno/hope-models` releases with the `HOPE_MODELS_TOKEN` secret), renders a neutral test picture and fails
  on a flat or broken one. Pictures are never saved as artifacts; it uploads and deploys nothing.
- `.github/workflows/chat-bench.yml` runs on pull requests that touch `App/LLMEngine.swift`, `Tools/ChatBench/**`,
  `scripts/bench_fetch.py` or the workflow itself, and by hand (`workflow_dispatch`). On a Mac runner it downloads
  the chat models (Hugging Face, and the private `chat-v1` release of `grahamdeno/hope-models` with the
  `HOPE_MODELS_TOKEN` secret), times replies on placeholder text and scores the yes/no classifier. It uploads only
  its timing log as a run artifact; it archives nothing and writes nothing to App Store Connect.
- `.github/workflows/motion-bench.yml` runs on pull requests that touch the GIF motion code
  (`App/GIFMotionRender.swift`, `App/VideoPipeline.swift`, `GIFMotion.swift`, `VideoMotion.swift`), `Tools/MotionBench/**`,
  `scripts/motion_fetch.py` or the workflow, and by hand. On Mac runners it checks Vision optical flow and the
  in-betweens on a synthetic pattern, and runs the optional AI video model from the private `video-v3` release of
  `grahamdeno/hope-models` (`HOPE_MODELS_TOKEN` secret) on a neutral still-life picture, logging only numbers
  (time per stage, peak memory). No artifacts; it uploads and deploys nothing.
- There is no `testflight` branch trigger, no `release` branch, no site and no listing workflow in this repo.
- A merge to `main` uploads and deploys nothing.
- Any change to a workflow, branch or path trigger updates this list in the same PR.

## Rules that must never be missed

- **The repo is private** and stays private. Never change its visibility.
- **TestFlight is internal testing only.** Never add external testers or public links, never submit for Beta App
  Review or App Review, and never release. There is no ship go for this app.
- **Two go-aheads, never mixed:** "merge" allows merging named PRs that trigger nothing above; "test build" allows
  one TestFlight upload for testing. Neither implies the other.
- **Never delete, force-push, rename, archive or transfer** anything without Graham's go.
- **No persona or explicit text in the repo.** No sample personas, no example prompts of that kind, in code,
  tests, docs, commit messages or screenshots. Persona text exists only on the phone, typed by Graham. Tests use
  placeholder tokens (`NAME_A`, `FACT_A`).
- **The hard-coded rules** in `PromptBuilder.fixedRules` (she is an adult; she never describes or roleplays anyone
  under 18) are never removed or weakened.
- **Every image is of an adult.** `ImagePrompt` always puts adult descriptors first, refuses any appearance or
  scene that mentions a minor or an age under 18, and keeps minor terms in the negative prompt. Never remove or
  weaken it. No sample images or image descriptions in the repo; the guard allows only the app icon as an image.
- **Her vision check is hard-coded.** `VisionPrompt.check` refuses any description of his photo that gives an age
  under 18 or mentions a minor; a refused photo is deleted and nothing is passed to the chat model. Never remove or
  weaken it.
- **Her reference photos follow the same adult-only rule.** Adding any needs an explicit 18+ confirmation, and when the
  vision model is present `VisionPrompt.check` runs on each one and on the combined look; a refused reference is
  deleted (if the combined answer is refused, all of them are). It lives only in
  Application Support/Hope/Images and is never committed, exported or written to Photos.
- **Her image descriptions are never shown.** `ImagePrompt.extractMarker` strips every description form from what the
  chat shows, and `visibleWhileStreaming` hides half-written ones; photos show only the image and her caption.
- **Photos stay inside the app.** Application Support/Hope/Images with complete file protection, behind the same
  Face ID lock. This covers both her photos and the ones he attaches. Never write to Photos, never share out.
  The one exception is his encrypted backup (`App/Backup.swift`, Settings > Backup, his request): everything in
  Application Support/Hope except the models, in one AES-256-GCM file keyed from his passphrase (PBKDF2-SHA256),
  handed only to the Files sheet when he taps it. It never goes to iCloud or anywhere else on its own, and the
  passphrase is never stored.
  The chat's photo gallery (`App/ChatGallery.swift`, his request) has Share and Save to Files for one of her photos at a
  time, only when he taps them; Save to Photos is left out of the share sheet and nothing is ever shared on its own.
- **Pictures, comics and captioned photos finish in the background** (`App/BackgroundRender.swift`, also used by
  `ComicJobs.run` and the Studio caption editor): iOS 26 continued processing (identifier
  `com.grahamdeno.hope.picture.*` in Info.plist), the short background time otherwise; an unfinished job is kept in
  `PendingRenders` and runs again, same seed, when he's back (comics draw only their missing cover and panels). The only
  notification text is "Your photo / GIF / comic / captioned photo is ready" (or "Your download is finished" for a
  chat model he started downloading); never what is in it. Model files come down resumably (`RangedFetch` in
  `App/PrivateModel.swift`: a kept `.partial` file, Range requests, a stall watchdog, real byte progress).
- **One model in memory at a time.** The chat, image and vision models are never loaded together; each is unloaded
  before another loads. The small draft model for faster replies loads only beside the chat model it speeds up.
- **On the device.** No account, no server, no analytics, no cloud model and no third-party code besides
  `tattn/LocalLLMClient` and `apple/ml-stable-diffusion`, each pinned to a commit in `Hope.xcodeproj`. The only
  network use is the one-time model downloads (chat model, then photo model, and the optional vision model) from Hugging Face in
  `App/ModelStore.swift`, and the optional downloads from his private `grahamdeno/hope-models` releases (his
  private photo model, portrait and landscape shape packs, the two hosted chat models and the draft model) through
  `App/PrivateModel.swift` (also the optional AI video model for GIFs, `video-v3`, `App/VideoMotionModel.swift`, only when he
  taps Download); and, only when he taps Download on a link he pasted, that one GIF or image, or that Reddit
  post's public JSON and its media (`App/LinkImageDownload.swift`, ephemeral session, size-capped; a video is made into a
  GIF on the phone in `App/VideoGIF.swift`); after the files pass their checks the app makes no network calls. No notifications. `scripts/privacy_guard.py` enforces this in CI, with a self-test.
- **Model files are never committed.** The app downloads them once.
- **Secrets** are never printed or committed.
- **Work on a branch.** Open a PR; merge on Graham's merge go.
- **Never claim a test passed** without the recorded result.

## Layout

- `App/`: the SwiftUI app (file-system synchronized group in `Hope.xcodeproj`).
- `Packages/HopeCore/`: pure logic with tests: prompt builder, memory cadence and fact parsing, model choice and
  load settings, setup interview steps, image prompt rules and the image model file lists.
- `scripts/privacy_guard.py`: the CI guard.

## Version

`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `Hope.xcodeproj`. Current: 1.0 (1). The TestFlight run sets the
build number to the workflow run number.
