# Hope

A private iPhone app for one person. It is never released and is installed only through internal TestFlight.

- SwiftUI, iOS 18 or later, iPhone 15 Pro or newer.
- Runs a GGUF model on the device with llama.cpp through `tattn/LocalLLMClient` (pinned to a commit).
- On first launch it downloads the model once from Hugging Face into Application Support (excluded from backup),
  checks its size and SHA-256, and then makes no network calls. A Files import is the fallback.
- Optional: a private photo model from your own private GitHub repository's latest release
  (Settings > Model > Private model). You paste a fine-grained read-only token once; it stays in
  the Keychain on this phone only and is used only for that download. Every file is checked
  against the release's manifest, then compiled on the phone. No model files or tokens are in this repo.
- Comics: tap a drawn comic in the library to read it full screen; swipe pages, pinch to zoom.
  - 8 GB phones: Llama 3.1 8B Lexi Uncensored V2, Q4_K_M (`bartowski/Llama-3.1-8B-Lexi-Uncensored-V2-GGUF`).
  - Smaller phones: Llama 3.2 3B Instruct abliterated, Q4_K_M (`QuantFactory/Llama-3.2-3B-Instruct-abliterated-GGUF`).
  - Context 8192 tokens, 4096 when memory is tight. Temperature 0.8, top-p 0.9, repeat penalty 1.1. The chat
    template comes from the GGUF file.
- Her voice (optional): Kokoro-82M (Apache-2.0) on Core ML through `mattmireles/kokoro-coreml` (pinned to a commit),
  from the private `voice-v1` release (Settings > Her voice). A speaker under each of her messages, and an optional
  Read her replies aloud switch (off by default).
- Photos: on-device Core ML Stable Diffusion through `apple/ml-stable-diffusion` (pinned to a commit).
  Default `apple/coreml-stable-diffusion-v1-5-palettized` (split einsum v2, compiled, 512 x 512, about 0.9 GB,
  downloaded once after the chat model with the same flow and checks); SDXL (`apple/coreml-stable-diffusion-xl-base-ios`,
  about 3 GB) is a Settings option on 8 GB phones. The chat and image models are never loaded together. Every
  image is of an adult (fixed adult descriptors, minor terms refused and negative-prompted). Her look is a profile
  field plus a saved seed; "Keep this look" on any photo saves its seed. Photos stay inside the app.
- Seeing his photos (optional): Gemma 3 4B it abliterated, Q4_K_M, with its f16 vision projector
  (`bartowski/mlabonne_gemma-3-4b-it-abliterated-GGUF`, about 3.3 GB), through llama.cpp's C API (the copy LocalLLMClient
  ships), called directly so each photo is normalised to 8-bit sRGB at 896 px and every failure names its step. It's downloaded the first time he attaches a photo, or from Settings, with the same flow and checks. He can paste a photo, pick one
  or take one. The chat model unloads, the vision model describes the photo and unloads, then the chat model
  replies with the description as hidden context. A description that indicates anyone under 18 is refused and never
  passed on. His photos are scaled down, stripped of metadata and stored only inside the app.
- Her look from photos: in Settings > Persona (and offered once after her first photo) he can add up to six
  reference photos from Photos (multi-select), Files or the clipboard, and remove any. He confirms they're of an adult,
  and when the vision model is installed each is checked as well, the same way as his photos. Each is tagged by
  framing (close-up, waist up, full body): by the vision model when it's installed, otherwise by hand, and a hand tag
  always wins. For every photo she sends, the reference tagged with the same framing as the request is the
  image-to-image start (SD 1.5; strength 0.70 to 0.55 from the "How close to her look" slider), with her saved seed;
  if none matches, it's text-to-image with the seed. A close-up is cropped square around the upper middle; waist-up and
  full-body references are fitted whole onto a blurred copy so her body isn't cropped. With the vision model
  installed, her written look is filled in from all the photos together and stays editable. The SD 1.5 download
  includes the VAE encoder; Apple's SDXL iOS build has no encoder, so SDXL uses the written look only.
- Image prompts follow his request: adult descriptors first, then framing taken from his words (full body by default,
  waist up, or close-up only when asked), then his request, her scene, her look and the style. The whole prompt stays
  within CLIP's 77 tokens, so the request is never cut off. Only a reference with matching framing is used, so a
  close-up can't force a headshot.
- Her photos in the chat show only the image and a short caption she writes for it (a separate chat-model call). The
  image description stays hidden: it's stored for memory and removed from anything shown, in any form the model
  writes it. Tap any image (hers or his) to view it full screen: pinch or double-tap to zoom, drag to pan, swipe down
  or X to close, and "Keep this look" on hers. There is no share sheet and no Save to Photos.
- Asking for a photo: there's no button. He asks in plain text ("send me a pic", "show me", "let me see that outfit").
  `PhotoIntent` spots the request in his message in code, and then the free chat is skipped: a dedicated prompt writes
  the hidden image description, a second one writes her short caption, and the photo is always sent. If one of her
  ordinary replies describes a photo in words ("here's a selfie of me…"), it's turned into a real photo and the
  description is never shown. The
  paperclip next to the text field attaches his own photo.
- Prompts are measured with the model's own tokenizer and chat template. Each reply gets up to 512 tokens and the
  prompt is trimmed to fit (oldest turns, then the summary, then the oldest facts), so prompt + reply never exceed
  the context; if it still can't be read it's retried once trimmed tighter. A failed reply shows Retry, which sends his
  last message again as-is. The chat model runs on llama.cpp's C API with an 8-bit KV cache, so phones with about
  1.3 GB to spare after the weights get 8192 tokens of context (else 4096), and the cache reuses the longest common
  prefix of the previous prompt.
- Studio tab, outside the chat: Captioned photos. He describes a photo and the words to put on it (kept verbatim), or
  lets her write them; picks top or bottom; generates and regenerates. The words are drawn onto the finished picture
  (bold white, black outline, wrapped and sized to fit) because Stable Diffusion can't draw text; caption words and
  quotes are removed from every image prompt. Editing the caption redraws it without rendering again. The gallery lives
  inside the app only, with no export.
- Chat gestures: swipe left on a message for Regenerate (hers) and Delete; a full swipe deletes. Undo appears for about
  five seconds and puts the message (and its picture) back in place. Long-press adds Copy for text and pictures (the
  clipboard is the only way a picture leaves Hope; there's still no Save to Photos or share sheet).
- Rooms (Settings > Rooms): rooms in his house, starting with Bedroom, Kitchen and Living Room, plus "Add space"
  for his own (rename and delete too). Each has up to 5 photos, kept in Application Support/Hope/Images with
  complete file protection, never in Photos, never in the repo. When his photo request names a room, or he picks
  one with the house button in the chat, the room's photo is the img2img starting image (strength 0.62, range
  0.55-0.70), so the room stays and she's added in. This works on SD 1.5 and WAI-Illustrious; Apple's SDXL has no
  VAE encoder, so there it uses only the room's name. Room photos must show nobody: he confirms that when adding
  them, and when the vision model is on the phone it removes any photo with a person in it.
- Captioned photos also take his own photos: from Photos (multi-select), Files, or Paste (for example an image
  copied in Safari, without going through Photos). They're re-encoded without metadata and kept in Application
  Support/Hope/Images with complete file protection. "Let her write it" has the on-device vision model read the
  photo (with the adult check; a photo that may show someone under 18 is deleted), then the chat model writes the
  caption. Text, placement (top, middle, bottom) and style (outline, bar, soft) can be edited, and the photo is
  re-drawn without changing the original.
- Studio: Comics. A title, a premise, a cast (her plus anyone else, all adults) and page layouts (splash, or 2 to 6
  panel grids). She drafts the script page by page (framing, scene, speaker, dialogue, caption per panel), all editable.
  Each panel is drawn with her look references and seed, and can be regenerated; dialogue and narration are drawn on
  top as bubbles and caption boxes, never by Stable Diffusion. Swipe through pages, tap for full screen. Every text in a
  comic goes through the adult-only check. Kept inside the app only, with no export.
- A short setup chat fills the persona profile on the phone; it can be edited in Settings.
- Memory: every message is saved (SwiftData, complete file protection), a running summary every 20 turns, and an
  editable "She remembers" list. Prompts are system prompt, remembered facts, summary, then recent turns.
- Memory upgrade: a pinned core identity sheet (Settings > Memory) read on every turn and never summarized; typed
  memories (about him, shared moments, inside jokes, preferences, current mood, plans) with importance and recency
  decay, pin/edit/delete, and updates that replace an old memory instead of duplicating it; on-device sentence
  embeddings (NaturalLanguage) to recall earlier messages; his own example lines of her voice plus replies he hearted;
  an optional check of each reply against the core sheet and pinned memories; date, time, time since he last wrote and
  upcoming plans. Per-turn notes go on his latest message, so the cached prompt prefix stays reusable.
- Hearts: double-tap or long-press her messages and photos. Hearted photos keep their full recipe (prompt, framing,
  seed, model, settings) and nudge later photos; similar requests reuse a hearted seed; "More like this" varies one.
  Deleted or redone photos become soft negatives.
- She writes first (Settings > She writes first): texts and photos she prepares while Hope is open and delivers at
  random times inside his hours. Optional local notifications only, titled "Hope" with no message text, and only when
  that setting is on. Photo style words for these live only on the phone.
- Photo style: Painterly (default, close likeness without the near-photo look) or Realistic; a light on-device face
  touch-up and film grain (Vision + Core Image, not a learned restorer).
- Captions library: "Send to Captions" on any chat image (hers or his) copies it in and opens the caption editor.
  Make a GIF from 2 to 20 library pictures or a same-seed variation sequence (frame time, loops, caption on every
  frame, ImageIO); save a GIF or image from a link he types or pastes (fetched only when he taps Download, checked to
  be an image, link kept as a note) or paste a GIF; GIFs play animated and can be captioned. Hearts in the library feed
  the same photo preferences as chat hearts; images without a recipe get neutral style tags read on the phone.
- Comics: a locked comic look (the illustrated model, fixed steps and guidance, neutral style tags, 1414 x 2000
  pages with a page border). One-prompt comics: a story and a page count (8 by default); she plans the title and cast
  (fixed look tags and a fixed seed per character), writes every page, then draws the cover (with title lettering)
  and every panel in the background with progress per page. Any panel can be redrawn or its words changed.
- Private model token: TestFlight builds carry a read-only token from an Actions secret (filled in at build time,
  never committed) that moves into the Keychain on first launch; the illustrated model then installs on its own.
- Intimate reference (Settings > Model): Face ID locked, adult-only confirmed photos with neutral tags, used as a
  starting image only when a request calls for that tag. Never leaves the phone.
- GIFs from chat photos: long-press one of her photos (or one of his she has looked at) and tap Make a GIF, or type
  "turn this into a gif". She renders a few image-to-image frames from that photo at low strength (0.35), with the
  photo's own prompt and look and seeds from one family, so the frames stay alike; her reply plays the GIF and a copy
  goes into the captions library. It waits its turn like a photo; the composer stays open.
- Private model fix: the illustrated-v1 release's first text encoder (CLIP-L) had been left at random weights during
  conversion, so every picture came out as the same colored texture. illustrated-v2 carries WAI-Illustrious v17's own
  CLIP-L, strictly loaded; the app replaces v1 by itself and makes no pictures with it in the meantime.
- Image smoke test (CI, `.github/workflows/image-smoke.yml`, `Tools/ImageSmoke`): renders one picture with each photo
  model on a Mac through the app's own `ImageEngine.swift`, fails on NaNs or near-uniform output, checks the private
  model's first text encoder against WAI-Illustrious v17 (and that the broken v1 is caught), and makes a chat GIF. Only
  numbers and a coarse text thumbnail are logged; no artifacts, no caches.
- UI smoke test (CI): a Debug-only harness opens the captions library, the GIF maker (from the + menu, as he does) and
  a chat GIF in the Simulator with a filled library and fails if the app crashes. Studio thumbnails are read at
  thumbnail size with ImageIO, off the main thread.
- Optional Face ID lock; the app covers its screen in the app switcher; no push notifications. While a job runs in the
  background, a discreet system banner may appear ("Working" / "Processing…"); it never names the work. No "ready"
  notice is sent. The only local notifications are the optional "Hope" pings when She writes first is on.
- Optional decoy journal (Settings > Decoy journal, the same `decoyEnabled` switch): after Face ID (when on), Hope
  opens to a simple journal (`DecoyJournal`; a few ordinary built-in notes, plus anything he adds or edits, kept in
  Application Support/HopeDecoy, never the chat model or Hope's own store). The real app opens only after his secret
  pattern, drawn on an invisible 3 × 3 grid over the whole screen (`DecoyPattern`); leaving Hope brings the journal
  back. The pattern is set in Settings (drawn twice) and kept only as a salted SHA-256 in the Keychain (this device
  only). The decoy can't be switched on without a pattern. Forgot it: iPhone Settings > Apps > Hope > Reset start
  screen (`App/Settings.bundle`), then open Hope; after Face ID or the passcode the decoy is turned off and the
  pattern removed. The decoy is a disguise, not a lock; Face ID is the lock.

See CLAUDE.md for the upload table and the rules.
