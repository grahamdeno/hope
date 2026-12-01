# GIF motion comparison (t131u/t132u) — status (local notes, not committed)

Branch gif-motion (worktree /workspace/hope-motion) off origin/build-14 66c0780 (build-17 candidate tip). Not pushed to build-14.
Samples: /workspace/hope-motion-samples/ (never in the repo).

## 10:40 ET Dec 1
- Started. Plan: HopeCore MotionWarp + FrameInterpolation (pure Swift, Linux-tested), app Motion picker (Current / Warp / In-between / AI video) with Compare, AI video feasibility (AnimateDiff/AnimateLCM SD1.5 Core ML) measured on macOS CI.

## 11:20 ET
- HopeCore GIFMotion.swift (MotionWarp drip/sway/breathe/shimmer, seamless loops; FrameInterpolation with flow projection,
  occlusion-aware mix, flow sign check). GIFMotionTests 10/10, all 132 core tests pass on Linux (box swift 6.1.2).
- Samples (Swift CLI using HopeCore, /workspace/hope-motion-work/motioncli): warp 384x512 24 frames 0.20–0.57 s on box CPU;
  in-between 5 keys -> 30 frames 1.10 s (OpenCV DIS flow as stand-in for Vision).
- AI video reference (PyTorch CPU, AnimateDiff-Lightning 4-step + SD1.5, img2vid strength 0.75, 16 frames 384x512, no CFG):
  101.8 s on box 8-core CPU fp32, peak RSS 14.35 GB (fp32 + whole-batch VAE decode). Coherent motion.
- App: GIFMotionRender.swift (Vision flow, warp/in-between), GIFMakerView Motion picker + Compare + mask painter,
  ChatController.releasePictureModel / exclusiveVideoWork. Not compiled yet (needs macOS CI).
- Core ML conversion of the motion UNet (16x4x64x48, iOS18, fp16) running on the box.

## 11:05 ET (times above were off; box clock is right: start 10:26, conversion 10:45)
- Core ML conversion on the box (no GPU, no RunPod spend): VideoUnet16 (AnimateDiff-Lightning motion module + SD1.5 UNet,
  fixed 1x4x16x64x48, iOS18, fp16) converted in 109 s after patching the motion GroupNorm to rank 4 (Core ML max rank 5);
  6-bit kmeans palettized 2.5 GB -> 942 MB. VideoEncoder 66 MB, VideoDecoder 95 MB, TextEncoder 235 MB (fp16).
- Private release grahamdeno/hope-models video-v1 (latest=false; latest is still illustrated-v2), 14 files + video.json +
  bench-picture.png, 1.40 GB. Repo hope-models PRIVATE.
- Branch gif-motion f5ede8a pushed; PR #18 (base build-14) opened for CI + motion bench. Not merged.
- Other worker: build 18 (66c0780) VALID 10:53 ET, in group Graham. They plan build 19 (t133u/t134u). I'll rebase onto
  build-14 right before shipping so the next build has both.
