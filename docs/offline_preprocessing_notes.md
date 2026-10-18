# Offline preprocessing - notes

Goal: make the app's offline preprocessing match the trainer's pipeline
("Pipeline A") closely enough that the on-device model sees essentially the same
input. This file records the reference, the targets, every change to a target or
to the reference, and the measured results. (Stage 1 and the start of Stage 2
written; later stages add results.)

## Pipeline A (the reference, from the trainer's code)

The trainer's code is `img = cv2.cvtColor(cv2.imread(path), cv2.COLOR_BGR2RGB)` and then
`gray = cv2.cvtColor(img, cv2.COLOR_RGB2GRAY)`; the live server (`D:\dr_backend\main.py`)
uses the same `RGB2GRAY`.

1. **Crop:** `gray = cv2 RGB2GRAY` of the RGB image (weights R 0.299, G 0.587,
   B 0.114); `mask = gray > 10`; bounding rectangle of the non-zero pixels, on the
   full-resolution image.
2. **Resize** to 224x224 with `cv2.resize` default (INTER_LINEAR).
3. **Contrast:** RGB -> LAB (cv2, 8-bit); CLAHE `clipLimit=2.0`, tile 8x8 on L only;
   LAB -> RGB.
4. **Scale:** float32 / 255.

### Correction to the reference (recorded)

The first version of the task text said the crop used "BGR2GRAY of the RGB image". That was
wrong. The Stage 1 goldens (and the first Stage 1 numbers) were generated with BGR2GRAY on the
RGB image. On the user's correction (RGB2GRAY, as the trainer and the live server do) **all
goldens - PNG and JPEG - were regenerated**, the golden tests were rerun against the existing
code, and the tables below are the corrected ones. For the record, using BGR2GRAY instead of
RGB2GRAY changes the crop box on 16 of the 40 parity images by 1-2 px per side. The backend was
not touched.

### OpenCV version

Reference implementation used for the goldens: OpenCV 5.0.0.93
(`test/tools/make_preprocessing_goldens.py`). **The Kaggle notebook that trained the model used
OpenCV 4.14.0** (told by the project owner). Two checks of 4.x against the 5.0.0.93 goldens:

* First check, **10 PNG cases only**: OpenCV 4.14.0 and 4.8.1 gave bit-identical results (crop box,
  resize and final tensor all identical). That result covered only those 10 cases.
* Full check on **all 40 parity images** (Pipeline A, final 224x224x3 tensor, 0-1 scale), OpenCV
  4.14.0 vs 5.0.0.93: crop boxes that differ **0 / 40**; images whose tensor differs at all
  **0 / 40**; mean |diff| 0.00000000 (worst 0.00000000); raw max |diff| 0.00000000.

The goldens were not switched to 4.x (they are identical anyway on these images). The 8-bit RGB->LAB
check below was run against OpenCV 5.0.0.93 only.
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

## Stage 1 result - the existing code, before any port (corrected goldens, RGB2GRAY)

The refactor that made the stages testable (`DrPreprocessor`) was checked to be
bit-identical to the old inline code on 15 files (10 PNG + 5 JPEG): max |old - new| = 0.

Golden comparison of the existing implementation (0-1 scale; target mean <= 0.01 and
99.9th percentile <= 0.07):

| Stage | src | n | mean avg (worst) | 99.9th pct (worst) | raw max | pixels > 0.05 | meeting targets |
|---|---|---|---|---|---|---|---|
| crop box (within 1 px) | PNG / JPEG | 10 / 5 | median 4 px off, worst 182 / 148 px | | | | 1 / 10, 1 / 5 |
| crop array (given the golden box) | PNG | 10 | 0.0000 | 0.000 | 0.000 | 0% | 10 / 10 (exact) |
| crop array (given the golden box) | JPEG | 5 | 0.0023 (0.0028) | 0.051 | 0.137 | 0.03% | 5 / 5 (decoder only) |
| resize 224 (input = golden crop) | PNG | 10 | 0.0097 (0.0122) | 0.451 | 0.777 | 1.49% | 0 / 10 |
| resize 224 (input = golden crop) | JPEG | 5 | 0.0095 (0.0117) | 0.447 | 0.757 | 1.42% | 0 / 5 |
| CLAHE (input = golden resize) | PNG | 10 | 0.0558 (0.0785) | 0.251 | 0.310 | 49.1% | 0 / 10 |
| CLAHE (input = golden resize) | JPEG | 5 | 0.0549 (0.0769) | 0.255 | 0.298 | 46.7% | 0 / 5 |
| scaling /255 | all | 15 | exact | | | | all |
| **end to end tensor** | PNG | 10 | **0.0726 (0.1046)** | 0.800 | 0.973 | 55.8% | **0 / 10** |
| **end to end tensor** | JPEG | 5 | **0.0727 (0.0926)** | 0.647 | 0.922 | 55.3% | **0 / 5** |

Reading it:

* **Crop:** the old code finds the box on a 400 px nearest-neighbour copy with
  "mean of R,G,B > 7". Pipeline A scans the full-resolution image with a
  weighted grey > 10, and on some images its box is set by a few isolated
  specks in the black border. Checked on two images (re-measured with RGB2GRAY): for `2b2f5a0f880d` the
  148-px strip that A keeps and the old code cuts off holds only 50 pixels above
  the threshold (of 227,328, i.e. 0.022%); for `69f43381317b` the 182-px strip holds
  29 (0.010%); the dense picture starts at about column 326 in both. So A's box
  is sensitive to stray pixels, and a faithful port has to scan the full-resolution
  image the same way. (JPEG compression changes such specks, so A's own box can
  move between a PNG and its JPEG copy.)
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

## Stage 2 results - the pure-Dart port (RGB2GRAY goldens, 15 cases + 40 images)

Per-stage golden tests, each stage fed with the previous stage's golden output (0-1 scale):

| Stage | Result vs Pipeline A |
|---|---|
| crop box | identical on 10/10 PNG and 5/5 JPEG (from libjpeg pixels); 40/40 identical on the 40 parity images. OpenCV-exact 8-bit gray (`(R*9798+G*19235+B*3735+16384)>>15`, verified on all 2^24 colours), full-resolution scan, no extra copy |
| resize 224 | **exact** (mean 0, max 0) on all 15; OpenCV's 11-bit weights and its vectorised vertical formula |
| RGB -> LAB | **exact on all 2^24 colours** (tables as OpenCV; one table entry, 324, needs -1 vs a correctly rounded float32 cube root) |
| LAB -> RGB | float formula, not OpenCV's integer path. Dart port vs OpenCV: 2.82% of samples differ on 262,912 random Lab colours (max 2 levels, mean abs 0.00011); **9.26%** of samples differ on the 15 real post-CLAHE images (209,057 of 2,257,920; always exactly 1 level, mean abs 0.00036) |
| CLAHE | **exact**: the L plane after CLAHE is identical to OpenCV's on all 15 cases (0 of 752,640 pixels differ). The LAB -> CLAHE -> RGB stage: mean 0.0004 (worst 0.0006), 99.9th pct 0.0039, raw max 0.0039, 0% of pixels > 0.05 - the whole remaining difference is the 1-level inverse-LAB rounding above |
| scaling /255 | exact |
| **end to end, port alone** | mean 0.0004 (worst 0.0006), 99.9th pct 0.0039, raw max 0.0039 - targets met 15/15; on all 40 parity images: 40/40 meet, worst mean 0.00059 |

Model level, same on-device `.tflite`, 40 parity images: **new port vs Pipeline A: 40/40 labels agree, mean |dP| on negatives 0.0046 (target <= 0.03), max |dP| 0.0248**. Old phone pipeline (measured on the phone): 38/40, 0.1323, max 0.655. Accuracy / sensitivity / specificity vs the true labels: Pipeline A and the new port both 97.5% / 100% / 95% (confusion [[19,1],[0,20]]); old phone pipeline 92.5% / 100% / 85% ([[17,3],[0,20]]).

JPEG decoder (information): the pure-Dart JPEG decoder differs from libjpeg (mean 0.0015-0.0023, raw max up to 0.137), which makes 2 of the 5 JPEG cases miss the 99.9th-percentile target when run from the file (mean 0.0062, worst 99.9th pct 0.078). Flutter's platform codec (`dart:ui` `instantiateImageCodec`, run in the Flutter desktop test environment) reproduced libjpeg's pixels **exactly** (0 differing samples) on all 5 JPEGs, and was faster there (12-204 ms vs 57-793 ms). It returns RGBA bytes and is called from the main isolate (how it behaves on a phone is not measured). Not added.


### Model level for the 5 JPEG cases (n = 5: far too small to conclude anything)

Same on-device `.tflite`; reference = Pipeline A on the JPEG file (libjpeg). Two ways of running the
Dart port: (b) from the stored libjpeg pixels (the port alone), (a) from the file with the pure-Dart
JPEG decoder.

| image | true | P(A) | P(b) | abs dP (b) | P(a) | abs dP (a) | labels A/b/a |
|---|---|---|---|---|---|---|---|
| e893e86dde94 | 0 | 0.0786 | 0.0795 | 0.0009 | 0.1137 | 0.0351 | 0/0/0 |
| a627eb8c08c5 | 0 | 0.0265 | 0.0243 | 0.0022 | 0.0315 | 0.0050 | 0/0/0 |
| 2b2f5a0f880d | 0 | 0.0021 | 0.0023 | 0.0001 | 0.0027 | 0.0006 | 0/0/0 |
| bb45257258cc | 1 | 0.5115 | 0.5356 | 0.0241 | 0.5790 | 0.0676 | 1/1/1 |
| 498f143c0374 | 1 | 1.0000 | 1.0000 | 0.0000 | 1.0000 | 0.0000 | 1/1/1 |

(b) label agreement 5/5, mean abs dP 0.0055, max 0.0241. (a) label agreement 5/5, mean abs dP 0.0217,
max 0.0676. With five images this says nothing about agreement rates or error rates; it only shows
that the decoder difference moves a probability by up to about 0.07 on this sample.

### Peak memory and time on desktop (12.2 MP image)

Measured with the plain Dart VM (`dart --packages=... mem_probe.dart`; one fresh process per case),
reading `ProcessInfo.maxRss` (peak resident set of the whole process, includes the background
isolate) after the run and `ProcessInfo.currentRss` just before it. The VM idle at 314-316 MiB
(it holds the compiled program), so the useful figure is "peak minus idle":

| input (4288x2848) | path | peak RSS | peak minus idle | time |
|---|---|---|---|---|
| PNG 4.6 MiB | app path (`preprocessFile`, no full-size copy) | 399 MiB | **85 MiB** | 1.6 s |
| PNG 4.6 MiB | step-by-step test path (makes a cropped copy) | 418 MiB | 102 MiB | 1.6 s |
| JPEG q90 0.7 MiB | app path | 474 MiB | **158 MiB** | 1.0 s |
| JPEG q90 0.7 MiB | step-by-step test path | 502 MiB | 185 MiB | 1.0 s |

A raw 12.2 MP RGB buffer is 36.6 MB, so the app path costs about 2.3x (PNG) to 4.3x (JPEG; the
pure-Dart JPEG decoder keeps per-component planes while decoding) that. This is a desktop Dart VM,
not an Android phone: the phone figure and the time on a phone (to be flagged if over 5 s) are not
measured yet (Stage 3).

### Decision rule for the JPEG decoder

Keep the pure-Dart JPEG decoder for now. Adopt the platform codec (`dart:ui`) only if the
phone-side JPEG results (Stage 3, real phone-side runs on JPEG inputs) miss the model-level targets
(label agreement below 97% or mean |dP| on negatives above 0.03); if they meet the targets with
the pure-Dart decoder, keep it and leave this item as a recorded risk.

### What was checked when this file was reviewed

The numbers above were re-checked against the actual run output (test summaries, the per-stage
tables, the model-level script output and the memory probe). Four statements had not been verified
when first written and were measured and corrected here: the border-speck counts (re-measured with
RGB2GRAY: 50 and 29 pixels, not 54 and 31), the real-image inverse-LAB rate (9.26%, measured on the
Dart port itself), the claim that CLAHE is exact (now measured: 0 of 752,640 pixels differ) and the
description of the platform codec (softened to what was measured).

## Stage 3 results - on the phone (Samsung Galaxy M14 5G, debug build of this branch, `integration_test/offline_preprocessing_device_test.dart`, run with `--no-uninstall`)

Method: the app's own path (`DrPreprocessor.preprocessFile` on a background isolate, pure-Dart JPEG
decoder) then the on-device `assets/models/dr_model.tflite`, threshold 0.5. Reference = Pipeline A run in
Python/OpenCV (RGB2GRAY) with the same `.tflite` on the PC. No setting was changed after seeing results;
the 100 fresh images were first read only for this run. Targets: label agreement >= 39/40 and >= 97/100,
mean |P_phone - P_A| on true negatives <= 0.03.

| Run | Images | Label agreement | Mean abs dP, true negatives | Mean abs dP, all / max | Targets |
|---|---|---|---|---|---|
| 1. parity40 PNG | 40 | **40/40** | **0.0089** (n = 20) | 0.0053 / 0.0839 | met |
| 2. parity100 PNG (fresh) | 100 | **100/100** | **0.0076** (n = 50) | 0.0053 / 0.1127 | met |
| 3a. parity40 as JPEG q90, pure-Dart decoder (reference: Pipeline A on the same JPEG) | 40 | **40/40** | **0.0147** (n = 20) | 0.0117 / 0.1204 | met |

Before the port (earlier on-device run of the old pipeline on the 40 PNG): 38/40 and 0.1323.

Accuracy / sensitivity / specificity against the true labels (confusion rows = true, columns = predicted):

| Set | Pipeline A | Phone |
|---|---|---|
| 40 PNG | 97.5% / 100% (20/20) / 95% (19/20); [[TN 19, FP 1], [FN 0, TP 20]] | identical: 97.5% / 100% / 95%; [[19, 1], [0, 20]] |
| 100 PNG | 95.0% / 94% (47/50) / 96% (48/50); [[TN 48, FP 2], [FN 3, TP 47]] | identical: 95.0% / 94% / 96%; [[48, 2], [3, 47]] |
| 40 JPEG | 97.5% / 100% / 95%; [[19, 1], [0, 20]] | identical: 97.5% / 100% / 95%; [[19, 1], [0, 20]] |

The 100-image run by true grade (phone label vs Pipeline A label; "DR" = the model's referable-DR label):

| True grade | n | A says DR | Phone says DR | Phone agrees with A | Mean abs dP |
|---|---|---|---|---|---|
| 0 | 50 | 2 | 2 | 50/50 | 0.0076 |
| 1 | 7 | 6 | 6 | 7/7 | 0.0016 |
| 2 | 34 | 32 | 32 | 34/34 | 0.0034 |
| 3 | 3 | 3 | 3 | 3/3 | 0.0009 |
| 4 | 6 | 6 | 6 | 6/6 | 0.0027 |

**100 images, 34 of them moderate (grade 2) and only 3 grade 3 and 6 grade 4, say little about Severe
and Proliferative.** The agreement there is 9/9, which is far too few images to conclude anything.

### JPEG decoder decision (rule above)

The pure-Dart decoder met every target on the phone (run 3a), so by the decision rule it stays the
default and the platform codec was **not** tried on the phone (the `parity_platform` mode in the device
test exists but was not run). The desktop finding (platform codec is pixel-identical to libjpeg) stays a
recorded option, not a measurement on the phone.

### Time on the phone

Preprocessing (decode + crop + resize + contrast, on the background isolate): PNG runs mean 701 ms (40)
and 851 ms (100), slowest 2.0 s and 2.6 s; JPEG run mean 528 ms, slowest 1.45 s (the 12.2 MP image).
Model run mean 160-220 ms, max 592 ms. Nothing above 5 s.

### Large photos on the phone (one at a time; no crash, no out-of-memory)

| Photo | Pixels | Result | Preprocessing time | `dumpsys meminfo` TOTAL PSS right after (KB) |
|---|---|---|---|---|
| `camera_test.jpg` (Galaxy M14 camera, 5.83 MB; a keyboard, not an eye - decode/memory/EXIF only) | 3060 x 4080 after rotation (stored 4080 x 3060, EXIF Orientation 6) | ran | **3.3 s** | 334,298 |
| synthetic noisy JPEG | 4000 x 3000 (12.0 MP) | ran | 1.25 s | 328,824 |
| synthetic noisy JPEG | 5000 x 5000 (25.0 MP) | ran | 2.4 s | 331,939 |
| synthetic noisy JPEG | 8160 x 6120 (49.9 MP) | ran | **4.2 s** (close to the 5 s flag) | 332,247 |

* The meminfo snapshots were taken right after each result while the process was held open. They show
  the steady state (about 330 MB PSS, about 53 MB native heap), **not the peak during decoding**, which
  was not captured; the absence of a crash is the only evidence about the peak.
* EXIF: the camera photo is stored with Orientation 6. The Dart decoder already returns it rotated
  (3060 x 4080, EXIF tag reported as 1 afterwards), and the phone tensor matches OpenCV's (EXIF applied)
  within mean 0.0059, 99.9th percentile 0.039, raw max 0.059 (0.014% of samples above 0.05); it is far
  from the un-rotated pipeline (mean 0.206). Consequence: for rotated JPEGs the decoder makes the rotated
  full-size copy itself, so the "no full-size copy" property holds only for upright images.
* Do not read anything medical into the camera photo's prediction (P 0.9475); it is not an eye.

### Limits

* Dataset photos only (APTOS-derived PNGs and JPEG copies made from them), not clinic or camera
  photographs of eyes; n = 40 and n = 100, mostly grades 0 and 2.
* The 40 JPEGs are re-encodes of the same 40 images as the PNG run, not independent images.
* The model's accuracy is not what is measured here: the phone is compared with Pipeline A, which
  itself misclassifies 1 of 40 and 5 of 100 (same images, same labels on both).
* Phone model runs differ from the desktop run by more than expected on a few near-boundary images
  (for example `a1b28bcbce00`: |dP| 0.084 on the phone vs 0.025 predicted from the desktop tensors);
  the cause was not investigated (different CPU/XNNPACK float behaviour is a possibility, not shown).
* One phone (Galaxy M14 5G), one debug build; release-mode speed and memory are not measured.
* The synthetic large JPEGs are noisy discs, not retinal photographs.

## Open items

Not resolved by this work; recorded so they are not forgotten.

1. **Image `a1b28bcbce00` (a true negative):** the phone's probability differs from Pipeline A's by
   0.084 in the 40-image PNG run (and 0.111 in the JPEG run), against 0.025 predicted from the desktop
   tensors run through the same model. It is also the worst gap in the earlier 40-image comparisons. The
   cause was not investigated (a float difference between the phone's and the PC's model runtime is a
   possibility, not a finding).
2. **Peak memory while decoding on the phone was not captured.** Only steady-state `dumpsys meminfo`
   snapshots were taken after each photo (TOTAL PSS about 330 MB); the large synthetic photos (up to
   49.9 MP) did not crash, which is the only evidence about the peak.
3. **The 100 fresh PNG images are used up as a test set.** They came from the validation split and have now
   been used for an evaluation, so any further change to the preprocessing needs a new fresh set; results
   on these 100 can no longer be treated as unseen.
4. **Only one real camera JPEG was checked** (one Galaxy M14 photo, a keyboard, not an eye). Real clinical
   camera or fundus-rig JPEGs have not been tested.
5. **Rotated JPEGs make a full-size rotated copy inside the decoder** (the `image` package applies the EXIF
   rotation while decoding), so the "no extra full-size copy" property holds only for upright images.
6. **Release-mode speed and memory are unmeasured** (all phone runs were debug builds on one phone).
7. The platform JPEG codec was measured only on desktop; it was not run on the phone because the pure-Dart
   decoder met every target (decision rule above).