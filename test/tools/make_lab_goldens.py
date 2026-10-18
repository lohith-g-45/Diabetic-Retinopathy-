"""Extra goldens for the 8-bit RGB<->LAB conversion, written OUTSIDE the repo (D:\\test_goldens\\_lab).

Synthetic colours only (no dataset images): random colours plus the structured cases where table-based
conversions are most likely to disagree (grey ramp, single-channel ramps, near-black cube).
  rgb_in.u8   N x 3 uint8 RGB        lab_ref.u8  cv2.cvtColor(rgb_in, COLOR_RGB2LAB)
  lab_in.u8   N x 3 uint8 Lab        rgb_ref.u8  cv2.cvtColor(lab_in, COLOR_LAB2RGB)
  lab_all.u8  cv2 RGB2LAB of ALL 2^24 colours, idx=(r<<16)|(g<<8)|b
"""
import json, os
import cv2
import numpy as np

OUT = r"D:\test_goldens\_lab"
os.makedirs(OUT, exist_ok=True)
rng = np.random.default_rng(20261018)

ramp = np.arange(256, dtype=np.uint8)
zeros = np.zeros(256, dtype=np.uint8)
parts = [
    rng.integers(0, 256, (262144, 3), dtype=np.uint8),              # random colours
    np.stack([ramp, ramp, ramp], -1),                               # grey ramp
    np.stack([ramp, zeros, zeros], -1), np.stack([zeros, ramp, zeros], -1), np.stack([zeros, zeros, ramp], -1),
    np.stack([ramp, ramp, zeros], -1), np.stack([zeros, ramp, ramp], -1), np.stack([ramp, zeros, ramp], -1),
    np.array([[r, g, b] for r in range(0, 24, 1) for g in range(0, 24, 1) for b in range(0, 24, 1)], dtype=np.uint8),  # near black
    np.array([[r, g, b] for r in range(232, 256) for g in range(232, 256) for b in range(232, 256)], dtype=np.uint8),  # near white
]
rgb_in = np.concatenate(parts).astype(np.uint8)
lab_ref = cv2.cvtColor(rgb_in.reshape(-1, 1, 3), cv2.COLOR_RGB2LAB).reshape(-1, 3)
lab_in = np.concatenate([rng.integers(0, 256, (262144, 3), dtype=np.uint8),
                         np.stack([ramp, np.full(256, 128, np.uint8), np.full(256, 128, np.uint8)], -1),
                         np.stack([np.full(256, 128, np.uint8), ramp, np.full(256, 128, np.uint8)], -1),
                         np.stack([np.full(256, 128, np.uint8), np.full(256, 128, np.uint8), ramp], -1)]).astype(np.uint8)
rgb_ref = cv2.cvtColor(lab_in.reshape(-1, 1, 3), cv2.COLOR_LAB2RGB).reshape(-1, 3)
for name, arr in (("rgb_in", rgb_in), ("lab_ref", lab_ref), ("lab_in", lab_in), ("rgb_ref", rgb_ref)):
    np.ascontiguousarray(arr).tofile(os.path.join(OUT, name + ".u8"))
# every one of the 2^24 colours, in the order idx = (r << 16) | (g << 8) | b  (50 MB)
idx = np.arange(1 << 24, dtype=np.uint32)
all_rgb = np.stack([(idx >> 16) & 255, (idx >> 8) & 255, idx & 255], -1).astype(np.uint8).reshape(4096, 4096, 3)
cv2.cvtColor(all_rgb, cv2.COLOR_RGB2LAB).tofile(os.path.join(OUT, "lab_all.u8"))
json.dump(dict(forward_pixels=int(len(rgb_in)), inverse_pixels=int(len(lab_in)), cv2=cv2.__version__), open(os.path.join(OUT, "meta.json.txt"), "w"))
print("forward pixels:", len(rgb_in), "inverse pixels:", len(lab_in), "cv2", cv2.__version__)
