# Hope

A private iPhone app for one person. It is never released and is installed only through internal TestFlight.

- SwiftUI, iOS 18 or later, iPhone 15 Pro or newer.
- Runs a GGUF model on the device with llama.cpp through `tattn/LocalLLMClient` (pinned to a commit).
- On first launch it downloads the model once from Hugging Face into Application Support (excluded from backup),
  checks its size and SHA-256, and then makes no network calls. A Files import is the fallback.
  - 8 GB phones: Llama 3.1 8B Lexi Uncensored V2, Q4_K_M (`bartowski/Llama-3.1-8B-Lexi-Uncensored-V2-GGUF`).
  - Smaller phones: Llama 3.2 3B Instruct abliterated, Q4_K_M (`QuantFactory/Llama-3.2-3B-Instruct-abliterated-GGUF`).
  - Context 8192 tokens, 4096 when memory is tight. Temperature 0.8, top-p 0.9, repeat penalty 1.1. The chat
    template comes from the GGUF file.
- Photos: on-device Core ML Stable Diffusion through `apple/ml-stable-diffusion` (pinned to a commit).
  Default `apple/coreml-stable-diffusion-v1-5-palettized` (split einsum v2, compiled, 512 x 512, about 0.9 GB,
  downloaded once after the chat model with the same flow and checks); SDXL (`apple/coreml-stable-diffusion-xl-base-ios`,
  about 3 GB) is a Settings option on 8 GB phones. The chat and image models are never loaded together. Every
  image is of an adult (fixed adult descriptors, minor terms refused and negative-prompted). Her look is a profile
  field plus a saved seed; "Keep this look" on any photo saves its seed. Photos stay inside the app.
- A short setup chat fills the persona profile on the phone; it can be edited in Settings.
- Memory: every message is saved (SwiftData, complete file protection), a running summary every 20 turns, and an
  editable "She remembers" list. Prompts are system prompt, remembered facts, summary, then recent turns.
- Optional Face ID lock; the app covers its screen in the app switcher; no notifications.

See CLAUDE.md for the upload table and the rules.
