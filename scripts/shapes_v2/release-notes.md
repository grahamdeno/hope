Private. Portrait (832 x 1216) and landscape (1216 x 832) packs for her character model, rebuilt 2026-12-04 to match `illustrated-v2-premium-e06` (the model the app draws with).

shapes-v1's character packs carried the UNet weights of `illustrated-v2-char` (the first character LoRA). These packs use the same shape programs (model.mlmodel and Manifest.json from shapes-v1, whose weight constants have identical offsets, types and shapes to the square model's, checked for all 828 + 873 constants per shape) with premium-e06's UnetChunk1 and UnetChunk2 weight.bin. VAE decoder and encoder are unchanged (identical to shapes-v1 and illustrated-v2).

Only the character kind is here; every other kind (his private model included) stays on shapes-v1. `shapes.json` lists each file with size and SHA-256. Do not share.
