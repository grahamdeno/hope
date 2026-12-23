# Hope

A personal iPhone app for Graham only. It is never released. Everything runs on the device.

## Uploads and deploys in this repo

Anything below uploads a build or changes something live. Check this list before every merge, push or workflow run.

| Trigger | What it does | Go-ahead needed |
|---|---|---|
| Running `.github/workflows/testflight.yml` (manual run only, `workflow_dispatch`) | Archives the iPhone app, signs it with the one saved Apple Development certificate ("Apple Development: Created via API (D4LY2W8ZB5)", ID `MUZ538D9PK`, secret `BUILD_CERT_P12`, expires 30 Nov 2027; it does not create a development certificate while that one is valid, and fails if the app was signed with any other), and uploads it to TestFlight for the Hope app record (bundle id `com.grahamdeno.hope`, with its Share extension `com.grahamdeno.hope.share`; both use the App Group `group.com.grahamdeno.hope`). Internal testing only. Does not add external testers, submit for Beta App Review or App Review, or release | Test build only |

Everything not listed here uploads and deploys nothing. If you find a trigger that isn't listed, stop and add it.

- `.github/workflows/ci.yml` runs on every pull request and every push to `main` (a newer push to the same PR or branch cancels
  the older run). It runs the privacy guard, the
  core tests (`Packages/HopeCore`) and compiles the iPhone app for the Simulator. It archives nothing, uploads
  nothing and writes nothing to App Store Connect.
- `.github/workflows/image-smoke.yml` runs only by hand (`workflow_dispatch`; it no longer runs on pull requests,
  because free Mac runners are scarce and it blocked TestFlight builds). On Mac runners it
  downloads each photo model (and his private model and the portrait and landscape packs from the private
  `grahamdeno/hope-models` releases with the `HOPE_MODELS_TOKEN` secret: shapes-v1, plus her character model
  `wren-photo-v1` (photo-real, with the portrait and landscape packs in its own shapes.json)), renders a neutral test picture and fails
  on a flat or broken one, and runs the photo upscaler from the private `upscaler-v1` release on it. Pictures are never saved as artifacts; it uploads and deploys nothing.
- `.github/workflows/chat-bench.yml` runs only by hand (`workflow_dispatch`; not on pull requests, for the same
  reason). On a Mac runner it downloads
  the chat models (Hugging Face, and the private `chat-v1` release of `grahamdeno/hope-models` with the
  `HOPE_MODELS_TOKEN` secret), times replies on placeholder text and scores the yes/no classifier. It uploads only
  its timing log as a run artifact; it archives nothing and writes nothing to App Store Connect.
- `.github/workflows/motion-bench.yml` runs only by hand (`workflow_dispatch`; not on pull requests, for the same
  reason). On Mac runners it checks Vision optical flow and the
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
  With a director row (`DirectorSheet`, every comic panel, cover, caption picture and chat photo) the opening says
  who is in the frame: her trigger word when her character model draws her, the count and gender tags, and always
  an adult marker (plus the mature tags on illustrated models; with her character model her trained age tag
  `CharacterModel.ageTag`, "late 20s", stands in for "mature female"; since `wren-photo-v1` her character model is
  photo-real, so it gets the plain photo opening, her trigger, "adult woman" and the age words from her look), all before anything else that describes the
  picture. The row's text goes through the same minor check, and the minor terms stay first in the negative.
  The comic judge (`ComicJudge`) throws a panel away when its AGES line indicates anyone under 18.
- **Every photo of her is checked as an adult** (`AdultGate`, HopeCore), whatever "Check each photo"
  says and whatever his words were (her photo-real model can undress her when he asked for clothes): chat photos
  (only from the camera button beside the message box, his rule) and the photos she prepares on her own. The vision
  model reads the picture and it is kept only when every apparent age is at least `AdultGate.intimateFloor` (23).
  A small face age model (`AgeEstimate`, `App/AgeModel.swift`, Core ML on the CPU and Neural Engine) looks first;
  only its clear answers are used (every face well above the floor, or a face clearly under 18) and anything else
  goes to the vision model. A photo that reads too young is redrawn once with a new seed, never more, and the
  reason shows on the photo. In the chat nothing of the picture shows while it's checked: her words come first, then a live status bubble (through "Checking the photo…"), then one reveal of the photo, clear and full size, only after it passes (his call), so a photo that fails is never on screen. No model to check with, no answer, a young-sounding word or any doubt: the photo is
  thrown away. ("young woman" or "young adult" beside an age at or above the floor is judged by that age;
  decimals and head-count labels in the answer are not read as ages, `AdultGate.cleaned`.) After a photo reads too
  young, her photos for the next 24 hours lead with older age words from the first draw (`AdultGate.leadsOlder`). In the background it
  waits until he's back (her own prepared photos are skipped there). Never remove or weaken it.
  Chat GIFs and moving clips (`MotionClip`, HopeCore; "Make a moving clip" on a chat photo, or a GIF ask that names
  a movement) check every drawn frame, and a clip also its source photo, before anything is written: intimate
  ones with the full check above, the rest with the face age model (a face clearly under 18 is dropped). A clip
  stops when its source photo fails or fewer than two keyframes pass.
- **Her vision check is hard-coded.** `VisionPrompt.check` refuses any description that gives an age under 18 or
  mentions a minor (her reference photos and Studio captions). His own photos in the chat use `VisionPrompt.checkSent`
  (his rule: what he gives her is not evaluated): only a minor shown with a sexual word or while the chat is intimate is
  refused; a refused photo is deleted and nothing is passed to the chat model. Never remove or weaken either line.
- **Her reference photos follow the same adult-only rule.** Adding any needs an explicit 18+ confirmation, and when the
  vision model is present `VisionPrompt.check` runs on each one and on the combined look; a refused reference is
  deleted (if the combined answer is refused, all of them are). It lives only in
  Application Support/Hope/Images and is never committed, exported or written to Photos.
- **Her image descriptions are never shown.** `ImagePrompt.extractMarker` strips every description form from what the
  chat shows, and her replies appear whole (typing dots while she writes, his request), so a half-written one is never shown; photos show only the image and her caption.
- **Photos stay inside the app.** Application Support/Hope/Images with complete file protection, behind the same
  Face ID lock. This covers both her photos and the ones he attaches. Never write to Photos, never share out.
  The one exception is his encrypted backup (`App/Backup.swift`, Settings > Backup, his request): everything in
  Application Support/Hope except the models, in one AES-256-GCM file keyed from his passphrase (PBKDF2-SHA256),
  handed only to the Files sheet when he taps it. It never goes to iCloud or anywhere else on its own, and the
  passphrase is never stored.
  What he shares to Hope (link-grab, his request) is saved quietly, only in Application Support/Hope/Images, as a
  `FoundItem` (`App/FoundLibrary.swift`), together with a private copy of each photo he sends her in the chat (only after
  her adult check passes). Saving posts nothing in the chat. The Found gallery (`App/FoundGalleryView.swift`) lists all
  of it, shared or not; she shows one at a time as her own message (`ChatMessage.found*`, shuffled so nothing repeats
  until all have been shown, paced by the "Show me what I've sent her" setting, only while Hope is open). No share,
  save or export button, no AirPlay, never in her photo gallery. Trim (videos and GIFs, `App/FoundTrim.swift`) works on a
  temporary file inside the app and replaces the original under the same name only after he confirms. Captions
  (videos and GIFs, the captions button in the Found viewer, `App/FoundCaptionEditor.swift`, his request) open a
  full-screen story-style editor on one paused still (tap to type on it, drag to move, pinch to size, `FreeCaption`
  in HopeCore; words shrink so a block never takes more than 40% of the height; optional Split top and bottom; Style, Sound and his caption list as small pop-ups), then save a NEW captioned copy in Found (no
  link on it); the original is never changed. A video's sound can be kept, taken out, or replaced by her voice
  reading the words once (Kokoro, through `VoiceGate` like any speech). No photo or chat model is loaded and
  nothing is screened (his rule for what he brings in). Videos are re-encoded only while Hope is open. A captioned copy (`FoundItem.loops`)
  plays over and over in the viewer, like a GIF, unless he is playing the gallery through. The App Group container is only the hand-off
  between the extension and the app.
  The chat's photo gallery (`App/ChatGallery.swift`, his request) has Share and Save to Files for one of her photos at a
  time, only when he taps them; Save to Photos is left out of the share sheet and nothing is ever shared on its own.
  Delete, from the grid's long-press menu or the full-screen More menu, asks first. It then removes that photo and its
  chat message together (the caption goes with the picture) and Undo puts both back for a few seconds, the same as
  deleting the message in the chat. Select on that grid picks several photos (GIFs too); its trash button asks once,
  then removes them and their messages together, with no undo. Select is always shown there; the Send to Captions
  switch below only hides that action.
  Photo diagnostics (`App/PhotoDiagnosticsExport.swift`, `App/PhotoBoothView.swift`, rules in HopeCore
  `PhotoDiagnostics`/`PhotoBatch`; his request): Settings > Models > Advanced > Send photo diagnostics makes one zip
  (report, photos.json, the picture engine log, and copies of the recent photos) and hands it only to the share sheet
  when he taps it; it is a temporary file, deleted when the sheet closes. A photo's picture goes in only when its
  adult check ran and passed. No token, chat text or anything else goes in. Photo Booth (same page) draws up to five
  prompts on one load of the photo model he picks, in one shape (`keepModelLoaded`, never beside another model: the
  upscaler, touch-up and adult check run after the photo model is let go), waits while the phone is seriously hot
  (stops after 30 minutes), never changes his photo model, and exports its run the same way. Picture copies
  (`diag-*.jpg`) live in Application Support/Hope/Images with the same protection, at most 30, cleared with Clear.
  Replies you loved (`App/LovedRepliesView.swift`, rules in HopeCore `LovedExport`; his request, 2026-12-10): a heart
  only, never a thumbs down (his call, so nothing he mostly likes is trained away). Double-tap or Heart in the
  long-press menu hearts her reply or photo; the closest hearted reply goes into her hidden turn note as a voice to
  match. Her sheet > Between you two > Replies you loved lists them, and Export for training writes each hearted
  reply as one chat conversation (the messages before it in the same sitting, then her reply; the system prompt she
  reads today first) as JSON lines for the next retrain of her chat model. It is built only when he taps it, handed
  only to the share sheet, and the temporary file is deleted when the sheet closes. A conversation the one text rule
  refuses (`ChildrenGuard.blocksText`) is left out.
  Studio > Captioned photos can take a zip (From a zip). Every image in it is kept inside Hope; nothing is written to
  Photos. Select on that gallery opens the caption editor for the
  photos he picked. Select on Her photos copies the picked photos into Captioned photos and opens that same editor
  (Send to Captions, the one the chat already uses). Both are Settings switches, on by default. Off hides the control.
  Photos already on the phone stay.
  Intruder photos (`App/IntruderWatch.swift`, his request): one front-camera frame, with no preview and no
  shutter (a frame from the video feed), when Hope's Face ID or passcode lock fails (failed match, Cancel, Enter
  Passcode or lockout; never the system closing the sheet) or after 25 seconds of use on the decoy journal without
  the pattern (counted from the first touch, stopped when Hope leaves the screen). Each has its own switch in
  Between us > Advanced > Intruder photos, both on by default. Only while Hope is in front, at most one every
  10 seconds, and only with camera access already allowed (asked only on the unlocked real app, never from the lock
  or the decoy). Kept in Application Support/Hope/Intruders with complete file protection; never in the chat,
  never given to any model, never written to Photos or sent anywhere. A banner on the unlocked app shows the time
  and the photo until he views or dismisses it.
  Auto-lock (`App/AutoLock.swift`, Settings > Between us, his request): with Face ID lock or the decoy on, Hope goes
  back behind them after 1, 2 or 5 minutes without a touch or typing (default 2, or off), at once when the phone
  lies face down (CoreMotion gravity only; the proximity sensor is never turned on), and whenever he leaves Hope.
  If her voice, a reading, a call or a Found video with sound is playing at the idle timeout, a 10-second warning
  with Stay open comes first. After a lock, Hope's audio keeps going only on headphones, Bluetooth or the car; on
  any speaker it pauses (`MediaHold`) and resumes from the same spot when he unlocks. Unplugging headphones pauses
  it too (Resume pill on the open app).
  Discreet mode (`App/DiscreetMode.swift`, rules in HopeCore `DiscreetAuto`; his request): the eye inside the
  chat's message box frosts every photo, GIF and video still in the chat (hers, his and Found), new ones too,
  until he taps it again; an eye-slash shows beside her name. Two fingers tapped anywhere in the chat frosts
  everything at once. Touch and hold one shows it only while the finger stays down; a tap does nothing and the
  long-press menus on hidden media are off. Home zone (on by default): frosted whenever he's more than
  `DiscreetAuto.homeRadius` (150 m) from his saved home spot, clear inside it; checked when Hope comes back and
  every 3 minutes while the chat is open, only with location already allowed (unknown changes nothing); his own
  off tap holds until he leaves Hope. "Set this place as home" in the eye's long-press menu saves the same home
  spot What she notices uses (rounded, never sent). Optional: every time Hope opens. It turns on as Hope leaves,
  so nothing flashes on return. UserDefaults only. The app switcher shows a solid dark screen (`PrivacyCover`).
- **Pictures, comics and captioned photos finish in the background** (`App/BackgroundRender.swift`, also used by
  `ComicJobs.run` and the Studio caption editor): iOS 26 continued processing (identifier
  `com.grahamdeno.hope.task.*` in Info.plist), the short background time otherwise; an unfinished job is kept in
  `PendingRenders` and runs again, same seed, when he's back (comics draw only their missing cover and panels). The
  system banner is generic for every job ("Working" / "Processing…" or "Almost done…") and never names the work. No
  "ready" notification is posted. iOS 27 blocks the Neural Engine in the background unless the app has
  `com.apple.developer.background-tasks.continued-processing.inference` (in `App/Hope.entitlements`; keep it, or
  photos and her voice stop when the screen is off). iPhones get no background GPU at all, so in the background her chat model runs on the CPU (a reply
  in progress moves to a CPU copy and carries on from the same token, `LLMEngine.moveToCPU`), the background time
  is asked for at his photo request, before her writing and the photo model's load (`BackgroundRender.reserve`,
  handed to the photo as it starts; let go when no photo starts, when he's back, and after 15 minutes at most;
  any background job whose progress stops for 20 minutes is ended, so the system indicator never stays open), the finishing filters run on the CPU (`App/CIRender.swift`), the photo check waits until he's back (never
  skipped), a background failure or stall never switches his photo model (it is redrawn, same seed, on return),
  and the Neural Engine's prepared copies in Library/Caches get the model protection class
  (`Storage.relaxPreparedModelCaches`) so they stay readable while locked. Model files come down resumably (`RangedFetch` in
  `App/PrivateModel.swift`: a kept `.partial` file, Range requests, a stall watchdog, real byte progress).
- **Locked starts (2026-12-09).** iOS starts Hope with the phone locked for its night jobs. The store
  (`Hope.store` and its journal files), the Hope folder and the settings file use the after-first-unlock
  class so those jobs can read them; Images, Intruders and Her album keep complete protection. Before the
  first unlock after a restart nothing can be read: `LaunchGuard` then opens nothing, reads no settings, ends
  every night job at once and quits as soon as the phone is unlocked. Never run "first launch" logic on
  settings that may have been read while locked. If his chosen hosted chat model is missing and the setup
  model is gone, a downloaded and checked hosted chat model is used instead of the first-run download.
- **Her overnight look back (2026-12-10, his request).** From 1 AM, only on the charger and a cool phone,
  she reads the day's messages again in parts (`DayReview` in HopeCore, `App/DayReviewScheduler.swift`,
  BGProcessingTask `com.grahamdeno.hope.day-review`, requires power, no network; also from Night mode or when Hope
  is opened on the charger at night) and keeps short notes in `RememberedFact`, including ideas they explored
  (IDEA) and follow-ups (ASK, with `askAfter`). It is her own background work in `ChatController` (only her chat
  model, never beside a reply, photo, comic or reading aloud; anything he starts stops it and it resumes from the
  last finished part). A due follow-up goes into her hidden turn note once ("ask how it went") and is never in
  "Things you remember". What goes to her AI keeps `ChildrenGuard.blocksText`. Notes show and delete in Her memory >
  What she remembers ("New last night", "She'll ask how it went"); the switch and Look back now are on Her memory
  (on by default). Night jobs launched before the first unlock end at once (`LaunchGuard`).
- **Her good-morning message (2026-12-10, his request).** `App/MorningPrep.swift`, rules in HopeCore
  `MorningMessage`, settings in She writes first (Good-morning message, I wake up at; Photo with it under Advanced;
  on by default, wake 7:00). A `BGProcessingTask` (`com.grahamdeno.hope.morning`, requires power, no network
  needed) from three hours before his wake time, after the overnight memory review: one text with her chat model
  (on the CPU in the background), then the chat model is let go and one calm, clothed morning photo is drawn with
  his current photo model (never switched or changed here), then the adult check (`AdultGate`) runs in the
  background: the face age model, then the vision model on the CPU (`VisionEngine` uses the CPU whenever Hope is
  in the background, longer time limit). Read too young: one redraw with a new seed; no check possible or no pass:
  the text goes alone. While the phone is locked the check's short-lived `check-` copy uses the after-first-unlock
  class and is deleted when the check ends; the kept photo is written with `Storage.writePicture`. One model at
  a time through `ChatController.backgroundTask` (it waits for other night work), never on a seriously hot phone,
  never off the charger. Text and photo name are kept in UserDefaults (`morningReady`) like her call message;
  opening Hope from 90 minutes before his wake time until noon puts it in the chat at once, with no model load.
  Not opened by noon: thrown away with its photo. No notification.
- **Downloads never wait for Wi-Fi** (his rule): no session refuses cellular, expensive or Low Data Mode
  networks, and no screen asks for Wi-Fi.
- **One model in memory at a time.** The chat, image and vision models are never loaded together; each is unloaded
  before another loads. The small draft model for faster replies loads only beside the chat model it speeds up.
  Her voice (Kokoro, about 82M parameters, `App/HerVoiceEngine.swift`) never makes speech while her chat model is
  writing or a photo is drawing (`VoiceGate`: whichever starts first, the other waits; her chat model or a photo
  waits at most 20 s before speech is stopped), and its model is let go before every photo.
  Her voice runs on the CPU and Neural Engine only (never the GPU), so it keeps reading with the screen locked
  (`UIBackgroundModes` has `audio` for that and for Picture in Picture). Call her (`App/CallHer.swift`, chat top
  bar menu: Voice call, Video call, Read a story, Read from her library): a short voice message she writes with
  her chat model and the same hidden turn note as her own texts. One is kept ready, written only in an idle minute
  while the phone is charging and her chat model is already loaded (`ChatController.callPrepTick`); its text and audio stay on the phone
  (UserDefaults `callReady`, Application Support/Hope/Voice) and her words go into the chat after the call. The
  video call's slideshow (`App/CallSlideshow.swift`) shows only pictures already in Hope: Her (his own album,
  Images/HerAlbum, picked from Photos by hand, complete file protection, never written
  to Photos; its ⋯ menu's Import a zip, `App/HerAlbumZipImport.swift` with `ZipMediaImport` in HopeCore, adds every
  video, GIF and picture in the zips he picks from Files, with no network: the clips made from her stills go here,
  never to Found, his choice; its videos play muted. It is also her secret stash (`HerStash` in HopeCore, his request): what he loads
  stays hidden (the Her source shows only files she has sent; a count says how many wait) until she sends it. With
  "Send from her secret stash first" on (default), her next message she writes first (a photo slot, or a text slot while
  anything is unsent) carries a copy of the oldest unsent file, picked only as it goes into the chat, and only then is it
  counted as sent (UserDefaults) and shown; after all are sent, a random one among those sent fewest times. No model is
  loaded for it; she draws one only when it is empty), Moments (her chat photos), NSFW (hearted, or a scene in the intimate word list), Found (photos, and
  videos always muted, one at a time, at screen size, none at serious heat). It never draws a new picture. Read
  it to me (`App/ReadAloud.swift`) reads a story or a book from where he left off, on her call screen (big
  FaceTime-style controls, a reader voice for reading only, Picture in Picture when he leaves for the chat or another
  app; the small player in the chat shows no title; the sentence she is reading is lit on the page and on the call
  screen, a tapped word moves her there, and 15 s back / 30 s forward move her by time estimated from her pace,
  `ReadAlong` in HopeCore); the lock screen shows only
  "Audio", never a title, name, artwork or text. While she reads she prepares nothing on her own; a photo he
  asks for still draws, and the reading plays on from what's already made. While she is speaking (reading, a
  message or a call), videos in Hope play without sound, and their sound comes back when she stops
  (`MediaHold`; a video's saved mute is never changed).
  Prepared audio (`App/PreparedAudio.swift`, his request): Prepare audio on a book or story makes her reading ahead,
  sentence by sentence (`ReadingScript` in HopeCore: sentence, paragraph and scene-break pauses, his Say it like
  list), only on the charger and a cool phone, through `VoiceGate`: in a background processing window with the
  screen off (`com.grahamdeno.hope.prepare-audio`, requires power), in Night mode, or at once on Prepare now
  (which keeps going when he switches apps, through the same continued processing as photos with the generic
  "Working" banner; away from Hope and off the charger it finishes only the book it started). Saved
  as AAC parts of about five minutes in Application Support/Hope/Voice/Prepared (model protection class so it
  plays locked, never backed up or shared); playback reads the files with no model, parts not made yet are read
  live. With Prepare her whole library on (default), her shelf is planned as he leaves Hope (`AudioPrepPlan`: books
  in progress, then the newest, up to his storage limit, default 1 GB); past the limit the least recently played
  audio is let go first, and audio of a book taken off the shelf goes with it. The engine sits behind
  `SpeechRenderer`: Chatterbox once it's downloaded and her voice file is made, Kokoro until then (`App/ChatterboxVoice.swift`,
  his pick, no engine switch; Settings > Her voice, with Emphasis and the remove buttons under Advanced; Chatterbox Multilingual, English, never its stock voice (his call: it sounds male). Her one voice is Kokoro's Nicole (his call,
  2026-12-08: no voice pickers anywhere; every speaker, call, reading and prepared audio uses it); Chatterbox reads
  in Nicole's voice, learned on the phone (`VoiceCloner`, CPU only) from a 20-second Kokoro clip of a neutral
  passage, the clip deleted after; any other Chatterbox voice file is deleted. His Emphasis setting with a little more on
  exclamations and quoted speech; every stage on the CPU and Neural Engine, never the GPU; the upstream watermark
  kept). Only one voice model is in memory: Kokoro is let go before Chatterbox loads and the other way round,
  Chatterbox waits while she reads live, and it is let go by her voice's rules (before every photo, idle, memory
  warning). Live reading stays on Kokoro. The reading call screen goes black after two
  minutes untouched (tap to show).
- **No guardrails outside AI generation (his rule).** Imports, saved media, Found, Her album, Studio photo and GIF
  imports, the Share extension and the Library keep what he brings in, with no content screening or 18+ prompts. What
  he gives her AI is not evaluated either, except the one line that stays: sexual content involving a minor
  (`ChildrenGuard.blocksText`: one sentence that puts a minor or his family next to a sexual word; `VisionPrompt.checkSent`)
  and his own Never mention list. That one text check is the only content check on text going into or out of her chat
  model; no other word lists, judge passes or rewrites. Stories are thrown away only for a minor word or age, or one of
  his family's or Never-mention names (`EroticLiterature.rejectsDraft`). Everything she generates
  keeps the adult-only and age rules above, as do her look and intimate reference photos.
  His caption list (`App/CaptionListViews.swift`, rules in HopeCore `CaptionList`; his request): a plain text file,
  one caption per line, imported from Files in the caption editor's "Pick from my list". Kept as he wrote it in
  Application Support/Hope/CaptionList.json (complete file protection), never sent anywhere. A caption stays in the
  list until a captioned photo is saved with exactly those words, then it is marked used. Making a picture keeps the
  caption's adult-only check (`ImagePrompt.mentionsMinor`).
- **On the device.** No account, no server, no analytics, no cloud model (except deeper thinking, his opt-in, under Talk mode below) and no third-party code besides
  `tattn/LocalLLMClient`, `apple/ml-stable-diffusion` and `mattmireles/kokoro-coreml` (her voice; its own Hugging
  Face downloader is never called) and `iliasaz/chatterbox-coreml` (Chatterbox, her prepared-audio reading voice; its
  `iliasaz/ruaccent-coreml` and `iliasaz/perth-coreml` come in through it on their `main` branch, as it declares, so
  they can't be pinned separately; Hope never calls their Hugging Face downloaders, and the watermark encoder loads
  from Chatterbox's own folder, though the package would fetch it from Hugging Face if that local copy failed to
  load), each pinned to a commit in `Hope.xcodeproj`. `ml-explore/mlx-swift` comes in
  with kokoro-coreml and is also listed directly (same 0.31.4 commit) only so Hope can set MLX to the CPU before her voice first loads (never at launch: MLX's Metal setup aborts on the Simulator)
  (`VoiceMLX` in `App/HerVoiceEngine.swift`): on the GPU it heated the phone and crashed in the background. The only
  network use is the one-time model downloads (chat model, then photo model, and the optional vision model) from Hugging Face in
  `App/ModelStore.swift`, Chatterbox's files (Chatterbox Multilingual Core ML and its watermark encoder,
  about 1.3 GB, plus its voice encoders, about 170 MB) in `App/ChatterboxVoice.swift` only when he taps Download (at the commit `main`
  names then, each large file checked against its SHA-256), and the optional downloads from his private `grahamdeno/hope-models` releases (his
  private photo model, portrait and landscape shape packs, the photo upscaler `upscaler-v1`, the adult check's face age model `age-v1`, her voice `voice-v1` (only when he taps Download), the hosted chat
  models from `chat-v1`, Wren 2 from `wren2-chat-2026-12-05` and Wren 2.2 from `wren22c-chat-2026-12-06` (only when he taps Download), and the draft model) through
  `App/PrivateModel.swift` (plus the update check for his own photo model, which reads only the latest release's name:
  on its own when Her mind opens, at most every six hours (or whenever an Update is showing) and only with his token
  saved, or from Check for updates in the photo model's details) (also the optional AI video model for GIFs, `video-v3`, `App/VideoMotionModel.swift`, only when he
  taps Download); and, only when he taps Download on a link he pasted, that one GIF or image, or that Reddit
  post's public JSON and its media (`App/LinkImageDownload.swift`, ephemeral session, size-capped; a video is made into a
  GIF on the phone in `App/VideoGIF.swift`); and, only when he shares a link to Hope (Share > Hope, or a link he
  pastes into the chat's text box or saves with Paste a link / Found's Paste button), the media in that one link (`App/FoundMediaFetch.swift`: a Reddit post (and, when
  Reddit only has a still of a link post, the page it links to), an X post's public embed answer, a RedGIFs clip
  through RedGIFs' public API with a guest token (no account), or a page's shared image or video tags or a direct
  file; ephemeral session, https only, size-capped). And, only for what he follows
  (Found > ⋯ > Following, `App/Following.swift`, `App/FollowingView.swift`, rules in HopeCore `RedGifsFollow`; his
  request): RedGIFs creators and tags, their newest clips and/or photos (Clips / Photos / Both per source, default
  Clips) through the same public API and guest token; subreddits and Reddit users (r/name, u/name), the photos in
  their newest posts from Reddit's keyless public listing (`reddit.com/r/<name>/new.json`,
  `/user/<name>/submitted.json`; Reddit closed new API keys in 2025 and may refuse it, and the row then says so);
  and gallery pages he adds by link, the page's pictures (one plain GET of that page, then each picture with the
  page as Referer). All through `FoundMediaFetch.RedGifsFollowSession`. A post or gallery whose title or tags mark
  it as involving minors (`ComicLink.refuses`) is skipped; nothing else is screened (his rule). With "Caption new
  photos from my list" on (default), each new still photo gets his next unused caption from his caption list,
  drawn at the bottom (`FollowingCaptions`, `CaptionRenderer.bake`, his last Found caption style), and that caption
  is marked used; with none left, photos come in plain. The schedule:
  when Hope opens (at most every 3 hours), on Check now, and in the background when iOS allows
  (`BGAppRefreshTask` `com.grahamdeno.hope.following-refresh`, `BGProcessingTask` `com.grahamdeno.hope.following`,
  charger only by default). Only the name, tag or page address and the clip ids are sent; cellular and Low Data Mode are allowed (no
  download in Hope ever waits for Wi-Fi, his rule); never on a warm phone, in Low Power Mode (unless he taps Check now) or while
  the phone is locked; each source has an on/off switch and a daily maximum (default 3); clips older than 14 days
  are never pulled; the smaller file comes first; clips are saved muted to Found with a `followLabel`, deduplicated
  by clip id. The list, the pulled ids and the counts are in UserDefaults; no notification and nothing in the chat. New pulled clips can be looked at one at a time in Found > Review new (Keep, Heart or Delete, his choice only; the reviewed mark is one date in UserDefaults). And, only when he turns on Weather in Settings > Her > What she notices (off by default), the weather from Apple
  WeatherKit (`App/WorldContextCenter.swift`, entitlement `com.apple.developer.weatherkit`): the only thing sent is a
  rough location rounded to about 11 km (`WorldContext.coarse`), never chat text, photos or anything else, and the
  location is not stored. The rest of what she notices (each its own switch; Focus through Hope's Focus filter
  `App/HopeFocusFilter.swift`, not a Siri or Shortcuts action; home/work/out/traveling against spots saved on the
  phone, rounded to about 100 m and never sent; calendar and reminders through EventKit; sleep, steps and workouts
  read-only from HealthKit, never written; the Music app's current song; the battery) is read on the phone only and
  goes only into the hidden turn note. During a Work, Sleep or Driving focus her own messages wait.
  With "Let her add reminders and events" on (off by default), she may end a reply with a hidden
  `[reminder: …]` / `[event: …]` line (`PhoneAction` in HopeCore); the chat shows it as a card
  (`App/PhoneActionCard.swift`) and EventKit saves it only after he taps Add. Nothing is ever saved on its own.
  And, only when he turns on Capitals games in What she notices (off by default), the Washington Capitals' public
  schedule and scores from the NHL's web API (`App/HockeyFeed.swift`: one plain HTTPS GET to api-web.nhle.com, no
  key or account, ephemeral session, no cookies, size-capped, a few times a day and every 15 minutes around game
  time; nothing about him is sent). The highlights link opens nhl.com in Safari only when he taps it.
  And, each only while its switch is on (off by default), small public feeds in `App/PublicFeeds.swift`: US public
  holidays (Nager.Date, once a year), Wikipedia's on-this-day events (once a day; nothing is skipped for tone),
  Open-Meteo air quality for a location rounded to about 11 km (at most hourly), and Open Library search with only
  the words he types, plus its covers. Plain GETs, ephemeral session, no cookies, size-capped; nothing about him is
  sent. Sunrise, sunset and the moon are worked out on the phone. The weather adds feels-like, UV and rain timing
  from the same WeatherKit answer.
  The Literature shelf can also hold books he brings in: his own DRM-free PDF (text pulled out with PDFKit on the
  phone; scanned PDFs have no text), EPUB and TXT picked from Files, and public-domain classics he searches for on
  Project Gutenberg (`App/GutenbergFetch.swift`: Gutendex search with only his words, then that book's text from
  gutenberg.org when he taps it). Only the text is kept, in the on-device store. And stories from a web link he adds
  (Library > Add from link, or Share > Hope > Add to her library; `App/StoryLinkFetch.swift`, rules in HopeCore
  `StoryLink`): only when he taps Add, the pages of that one story (page 2, 3 and on, at most 60), one plain GET each,
  https only, ephemeral session, no cookies, size-capped, no web view; from Safari, page 1 is the page Safari handed
  over. Only the story text, title and author are kept, as one plain book (source "web"), with no content screening;
  he can edit it like any shelf story. When the link is a comic gallery instead (`ComicLink` in HopeCore), its page
  pictures are downloaded in order across the gallery's pages (`App/ComicLinkFetch.swift`: same rules, the gallery page
  as Referer, at most 400 pictures), kept only in Application Support/Hope/Images with complete file protection, and
  shown as a comic in the comic reader (`Comic.importedPages`; rename only, never used as an idea for her own
  comics). No screening, except the one line that stays: a gallery whose title or tags mark it as involving minors
  (loli, shota, underage and the like) is refused and nothing of it is kept. Found links, shared files and these library links
  all go through one saved queue (`FoundMediaCenter`, records in HopeCore `LinkQueue`, addresses and file names only,
  UserDefaults `linkQueue`): Add from link closes at once, each job asks for background time like his photos
  (`BackgroundRender`, `.download`), a job stopped by iOS or a lost connection runs again from the start when he's back
  (at most `LinkQueue.maxTries` times), and nothing is saved half done (a story or comic with pages missing for that
  reason is never kept). And, only when he turns on Read links I send (her Info tab or What she notices; off by
  default), the one web page he sends her from the chat's + > Link, or shares to Hope when it has no photo or video
  (`App/LinkReader.swift`: one plain GET, https only, ephemeral session, no cookies, size-capped, no URL literals;
  nothing about him is sent). Only a short opening of the page (`LinkPage` in HopeCore, minus anything the adult-only
  rule flags) goes into her turn note for two hours; nothing from the page is stored. Send her a book (+ panel) puts
  a PDF, EPUB or TXT into her Literature shelf ("her library") the same way as Literature's import. Send later keeps
  his scheduled message on the phone and sends it when it's due while Hope is open (no notifications). Importing a book or pasting a story works like a plain
  reader: the text is kept as it is, with no content screening at import or display (his request). The adult-only
  rule (`ChildrenGuard.blocksText`) applies where that text goes to her AI. "Talk about it with her" puts
  the title and about 120 words of where he is into her turn note for two hours. Her bookshelf (`App/BookshelfViews.swift`,
  `App/BookshelfStore.swift`) keeps nightly reading minutes and the shelves he names in UserDefaults (ids and
  numbers only, no book text). Her one line on its "Pick up where you left off" card is written only when her
  chat model is already loaded, the phone is cool and she isn't reading aloud (never a warm-up); "Where we left
  off" on a book's page only when he taps it. Both send only `LibraryImport.passage` (the adult-only rule
  applies) and are kept in memory only. Covers are drawn from the title; the shelf never runs the photo model. The Share extension (`ShareExtension/`) makes no network calls; it only leaves the link or file in the
  App Group inbox, which the app empties into its own storage when it opens. From Safari, its `StoryPage.js` only
  reads the open page (address, title, HTML) for Add to her library; it makes no requests. After the files pass their checks the
  app makes no network calls. No notifications (his call, 2026-12-18: what she writes first waits in the chat; `NotificationCleanup` in `App/Initiative.swift` only removes what older builds scheduled, once, and the guard refuses anything there that asks for permission or schedules). The chat has no mic of its own (his call, 2026-12-10: he dictates with the
  keyboard's mic); any speech recognition added later must set `requiresOnDeviceRecognition = true`. `scripts/privacy_guard.py` enforces this in CI, with a self-test.
- **Talk mode** (`App/TalkModeCenter.swift`, rules in HopeCore `TalkMode`; his request, 2026-12-10): her chat moves
  between a passionate and a thoughtful register (serious ideas, philosophy). Each message he sends gets one
  yes/no vote from word cues plus Apple's on-device sentence embedding (the vector already stored for recall), so
  no model is loaded or downloaded for it and nothing leaves the phone. Two votes in a row change the register; an
  intimate message brings her back at once. The register adds one line to the hidden turn note (never the system
  prompt, so the cache is kept), cools the temperature (sampler only, never a reload) and lets thoughtful replies run
  longer, blended over the first two replies after a change. + panel > Talk mode: Auto, or hold Passionate or
  Thoughtful. UserDefaults only; the engine log records votes, never text.
  Deeper thinking (his request, 2026-12-10; Her mind > Deeper thinking): with his own Anthropic API key saved
  (Keychain only, this device, never logged) and the switch on, a thoughtful reply is written by Claude
  (`claude-opus-5-5`, `App/ThinkingCloudClient.swift`: one HTTPS POST to api.anthropic.com per thoughtful reply,
  ephemeral session, no cookies, cellular allowed) and her chat model isn't loaded for it. What goes out is decided
  only by HopeCore `ThinkingCloud`: her name, the lines of her character with no intimate, family or Never-mention
  words, the fixed adult rules, and the recent turns with none of those words; never memories, the summary, the
  turn note (calendar, health, location), photos or anything else. Intimate chat never leaves the phone. No key,
  no signal, an error, a refusal, his newest message holding such a word, a photo request or a photo he sent:
  Wren answers on the phone as usual. What comes back goes through `ChildrenGuard.blocksText` like any reply.
  The privacy guard requires the client to build its request only through `ThinkingCloud`.
  The hard switch (his request, 2026-12-10): + panel > Thoughtful talk, or Thoughtful at the top of her name pill's
  touch-and-hold mood menu (the pill's second line then reads Thoughtful in teal; picking any mood ends it), holds her on thoughtful (Talk mode's Thoughtful choice) until he ends it. While it's on and his key is saved,
  only the turns said since he turned it on go to Claude (`ThinkingCloud.sessionTurns`, cut by
  `TalkModeCenter.thoughtfulSince`), as written, with no app-side screening except `ChildrenGuard.blocksText`
  (his choice; he uses it for philosophy and life questions). Those turns and Claude's replies stay in the chat
  like any others, so she keeps learning from them: recall embeddings, hearts, her day notes, and the memory
  upkeep they're due, owed to her next on-phone reply (`scheduleUpkeep(deferred: true)`).
- **Model files are never committed.** The app downloads them once.
- **Secrets** are never printed or committed.
- **Work on a branch.** Open a PR; merge on Graham's merge go.
- **Never claim a test passed** without the recorded result.

## Layout

- `App/`: the SwiftUI app (file-system synchronized group in `Hope.xcodeproj`).
- `Packages/HopeCore/`: pure logic with tests: prompt builder, memory cadence and fact parsing, model choice and
  load settings, setup interview steps, image prompt rules and the image model file lists, the director sheet
  (`DirectorSheet.swift`) and the comic judge (`ComicJudge.swift`).
- `scripts/privacy_guard.py`: the CI guard.

## Model updates

- Her photo-real character model (`wren-photo-v1`) is off the phone at his request (2026-12-08):
  `ModelStore.retireCharacterModelOnce` switches the photo model to his own private model once, deletes the
  character folder and its shape packs, and `installCharacterModel` never downloads it again. His private model,
  its download, update and token path are unchanged.
- Her mind (Settings > Models) shows each model by name with a status dot (green ready, orange working or an update
  waiting, red a problem) and one button only when something is needed (Update, Download, Try again). Tapping the
  name opens its details in place (status, size, Check for updates, Switch back, GitHub token). The model guide sheet
  shows one status line, one bar, one plain message and one button; its steps open behind "All steps".
- The Updates choice (`ModelUpdates.Mode`), the other chat models, Faster replies and
  Creativity (the chat temperature, Steady to Surprising) are in Models > Advanced.
- Settings pages keep only everyday choices on their main screen; everything else sits on one Advanced page per
  area (Her camera, Her mind, Her voice, She writes first, What she makes, What she notices, Between us). Moving a
  switch never changes its saved value or default.
- While a working photo model is on the phone, an update downloads beside it, then prepares (compiles) only while
  charging and cool, or after Prepare now, and never on a hot phone (`ModelUpdates.prepareGate`). Nothing is loaded
  just to prepare it. The swap waits for any picture still drawing. The previous model stays for Switch back until
  he removes it.
- The model guide (`App/ModelGuide.swift`, steps in HopeCore `ModelGuide`) walks him through a new chat or photo
  model step by step: download, checksum, prepare, switch, then a real reply or photo. Its check marks come only
  from real state (`ModelProof` records loads, replies and photos by model file or kind). It never loads a model
  or draws a test picture itself. It opens on its own once for each id in `ModelGuide.newChatModelIDs` and each
  newer photo release; add a new hosted chat model's id there when a build adds one.

## Version

`MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `Hope.xcodeproj`. Current: 1.0 (1). The TestFlight run sets the
build number to the workflow run number.

## Share extension and App Group (link-grab)

- Targets: `Hope` (`com.grahamdeno.hope`) embeds `HopeShare` (`ShareExtension/`, `com.grahamdeno.hope.share`,
  product `HopeShare.appex`). Both carry `com.apple.security.application-groups` = `group.com.grahamdeno.hope`.
- Signing stays automatic. The TestFlight run's `-allowProvisioningUpdates` with the App Store Connect API key is
  expected to register the extension's App ID, the App Group, and add the App Groups capability to the app's ID
  on its own (the key needs the Admin role, or App Manager with access to Certificates, Identifiers & Profiles).
  If the first run fails at signing, do it once by hand in the Developer portal: Identifiers > App Groups > +
  `group.com.grahamdeno.hope`; Identifiers > `com.grahamdeno.hope` > enable App Groups and tick that group;
  Identifiers > + App ID `com.grahamdeno.hope.share` with App Groups and the same group. The App Store Connect
  API has no endpoint for creating App Groups. No new App Store Connect app record is needed (the extension
  ships inside Hope's build).
- The run checks that the embedded extension is signed with the same saved certificate and that both bundles
  carry the App Group before it uploads.
