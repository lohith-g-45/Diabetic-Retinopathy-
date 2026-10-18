# Offline preprocessing - notes

Goal: make the app's offline preprocessing match the trainer's pipeline
("Pipeline A") closely enough that the on-device model sees essentially the same
input. This file records the reference, the targets, every change to a target and
the measured results. (Stage 1 of 3 written; Stages 2 and 3 add results.)

## Pipeline A (the reference, from the trainer's code)

1. **Crop:** `gray = cv2 BGR2GRAY of the RGB image` (note: BGR2GRAY applied to an
   *RGB* array, i.e. weights R 0.114, G 0.587, B 0.299); `mask = gray > 10`;
   bounding rectangle of the non-zero pixels, on the full-resolution image.
2. **Resize** to 224x224 with `cv2.resize` default (INTER_LINEAR).
3. **Contrast:** RGB -> LAB (cv2, 8-bit); CLAHE `clipLimit=2.0`, tile 8x8 on L only;
   LAB -> RGB.
4. **Scale:** float32 / 255.

Reference implementation used for the goldens: OpenCV 5.0.0.93 (`test/tools/make_preprocessing_goldens.py`).
The cv2 version the trainer used is not known.

### Finding: the live server uses a different grey conversion

`D:\dr_backend\main.py` computes the crop mask with `COLOR_RGB2GRAY` (weights R 0.299,
G 0.587, B 0.114). Pipeline A, as specified, uses BGR2GRAY on the RGB image. On the
40 parity images the two give a **different crop box on 16 of 40** images, by 1-2 px
per side (largest 2 px, e.g. `6298468d7d75`: left edge 193 vs 191). The goldens use
Pipeline A as specified. This is recorded here only; the backend was not changed.

## Targets (written before porting)

Tensor level, per image vs Pipeline A, 224x224x3 on the 0-1 scale:

* crop box identical to A's, or within 1 px on every side;
* mean |diff| <= 0.01;
* 99.9th-percentile |diff| <= 0.07;
* also reported (no pass/fail): the raw max and the fraction of pixels above 0.05.

Model level, phone vs Pipeline A (on the 40 images, later on the fresh 100):

* label agreement >= 97% (>= 39/40 and >= 97/100);
* mean |P_phone - P_A| on true negatives <= 0.03.

Speed (on the phone): report the preprocessing time for a 12 MP JPEG; flag anything
over 5 s and any out-of-memory.

### Recorded changes to the targets

| When | Change | Reason |
|---|---|---|
| Before Stage 1 | The tensor target "max |diff| <= 0.1" was replaced by "99.9th percentile <= 0.07" (+ report of raw max and fraction > 0.05). | A feasibility run showed that cv2's CLAHE has a cliff: it hands out the clipped-histogram remainder with `step = 256 / residual`, so a change of one pixel in the clipped count (which a +-1 difference in the LAB conversion can cause) shifts a whole tile's lookup table by about 20 grey levels. A few pixels can therefore differ a lot without the port being wrong, so a hard max is the wrong test. |

## Goldens (outside the repo)

`D:\test_goldens\<case>\` holds, for each case: `meta.json`, `crop.u8`, `resize.u8`,
`clahe.u8` (uint8 RGB, before /255) and `tensor.f32` (float32 224x224x3, 0-1); the
JPEG cases also have `source.jpg` and `decoded.u8` (full-size RGB as libjpeg decodes it).

* 10 PNG cases from `D:\parity40` (a spread of labels and sizes, 819x614 up to 12.2 MP,
  plus the images where the old phone pipeline went wrong);
* 5 of those 10 as full-size JPEG q90 (written to the goldens folder).

They are derived from dataset images and are **not** committed. Regenerate with
`python test/tools/make_preprocessing_goldens.py` (needs OpenCV and numpy). The tests
in `test/offline_preprocessing_golden_test.dart` skip themselves with a clear message
when the folder is missing, and can be excluded with `--exclude-tags golden`.

Each stage is tested twice: **in isolation** (fed with the previous stage's golden
output, so a failure names the responsible stage) and **end to end**.

## Stage 1 result - the existing code, before any port

The refactor that made the stages testable (`DrPreprocessor`) was checked to be
bit-identical to the old inline code on 15 files (10 PNG + 5 JPEG): max |old - new| = 0.

Golden comparison of the existing implementation (15 cases; 0-1 scale):

| Stage | mean |diff| avg (min..max) | 99.9th pct (min..max) | raw max | pixels > 0.05 | cases meeting targets |
|---|---|---|---|---|---|
| crop box | - | - | - | - | **2 / 15** within 1 px (median 4 px off, worst 182 px) |
| crop array (given the golden box) | PNG exactly 0 | | | | all |
| resize 224 (input = golden crop) | 0.0096 (0.0065..0.0122) | 0.180..0.447 | 0.777 | 1.5% | 0 / 15 |
| CLAHE (input = golden resize) | 0.0557 (0.0303..0.0799) | 0.114..0.255 | 0.314 | 48.5% | 0 / 15 |
| scaling /255 | exact | | | | all |
| **end to end tensor** | **0.0727 (0.0500..0.1046)** | 0.255..0.800 | 0.933 | 55.7% | **0 / 15** |

Reading it:

* **Crop:** the old code finds the box on a 400 px nearest-neighbour copy with
  "mean of R,G,B > 7". Pipeline A scans the full-resolution image with a
  weighted grey > 10, and on some images its box is set by a few isolated
  specks in the black border. Checked on two images: for `2b2f5a0f880d` the
  148-px strip that A keeps and the old code cuts off holds only 54 pixels above
  the threshold (of 227,328, i.e. 0.024%); for `69f43381317b` the 182-px strip holds
  31 (0.011%); the dense picture starts at about column 326 in both. So A's box
  is deliberately-or-not sensitive to stray pixels, and a faithful port has to scan
  the full-resolution image the same way. (Side effect to keep in mind: JPEG
  compression changes such specks, so A's own box can move between a PNG and its
  JPEG copy.)
* **Resize:** the average error is near the target but the 99.9th percentile is large.
  The old code samples at `x * scale` (no half-pixel offset); cv2 samples at
  `(x + 0.5) * scale - 0.5`. Edges of the fundus disc differ the most.
* **CLAHE:** the old code runs CLAHE on HSL lightness with a simplified clip /
  redistribution; Pipeline A runs cv2's CLAHE on the LAB L channel. This is the
  largest contributor to the end-to-end error.
* **Scaling** is already exact.
* **JPEG decoding** (information, not a target): the Dart `image` package's JPEG
  decoder differs from libjpeg by mean 0.0015-0.0023, 99.9th percentile up to
  0.043, raw max up to 0.137 (0-1 scale) on the 5 JPEG cases. This sets a floor
  for JPEG inputs that a preprocessing port cannot remove.
