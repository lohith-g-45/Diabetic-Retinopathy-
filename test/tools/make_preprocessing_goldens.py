"""Goldens from Python Pipeline A (the trainer's reference), written OUTSIDE the repo (D:\\test_goldens).

Pipeline A (trainer code: img = cv2.cvtColor(cv2.imread(path), COLOR_BGR2RGB); gray = cv2.cvtColor(img, COLOR_RGB2GRAY)):
  crop   : gray = cv2 RGB2GRAY of the RGB image; mask = gray > 10; bounding rect of non-zero pixels
  resize : 224x224, cv2.resize default (INTER_LINEAR)
  clahe  : RGB->LAB (cv2, 8-bit); CLAHE clipLimit 2.0, tile 8x8 on L only; LAB->RGB   (uint8, before /255)
  tensor : float32 / 255
Only D:\\parity40 is read. D:\\parity100 is never touched.
"""
import csv, json, os, shutil, sys
import cv2
import numpy as np

SRC = r"D:\parity40"
OUT = r"D:\test_goldens"

# 10 of the 40: a spread of labels, sizes, crop shapes, plus the images where the old phone pipeline went wrong
PNG_IDS = [
    "e893e86dde94",  # neg  - old phone: false positive (0.07 -> 0.73)
    "d8da9de62743",  # neg  - old phone: false positive (0.04 -> 0.59)
    "0d9a9896f801",  # neg  - old phone: 0.04 -> 0.42
    "69f43381317b",  # neg  - old phone: 0.007 -> 0.29
    "a627eb8c08c5",  # neg  - smallest (819x614)
    "2b2f5a0f880d",  # neg  - real border crop (179,84)
    "bb45257258cc",  # pos  - grade 1, A is borderline (0.56)
    "3128eb593012",  # pos  - grade 2, 2588x1958
    "2f7789c1e046",  # pos  - grade 4, 1504x1000
    "498f143c0374",  # pos  - grade 3, 12.2 MP
]
JPG_IDS = ["e893e86dde94", "a627eb8c08c5", "2b2f5a0f880d", "bb45257258cc", "498f143c0374"]


def pipeline_a(path, gray_code=cv2.COLOR_RGB2GRAY):
    bgr = cv2.imread(path, cv2.IMREAD_COLOR)
    rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
    gray = cv2.cvtColor(rgb, gray_code)            # RGB2GRAY (the trainer's and the live server's)
    mask = (gray > 10).astype(np.uint8)
    x, y, w, h = cv2.boundingRect(mask)
    crop = rgb[y:y + h, x:x + w]
    resized = cv2.resize(crop, (224, 224))         # INTER_LINEAR
    lab = cv2.cvtColor(resized, cv2.COLOR_RGB2LAB)
    l, a, b = cv2.split(lab)
    l = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8)).apply(l)
    clahe = cv2.cvtColor(cv2.merge((l, a, b)), cv2.COLOR_LAB2RGB)
    tensor = clahe.astype(np.float32) / 255.0
    return dict(rgb=rgb, box=(int(x), int(y), int(w), int(h)), crop=np.ascontiguousarray(crop),
                resized=resized, clahe=clahe, tensor=tensor)


def box_only(path, gray_code):
    rgb = cv2.cvtColor(cv2.imread(path, cv2.IMREAD_COLOR), cv2.COLOR_BGR2RGB)
    gray = cv2.cvtColor(rgb, gray_code)
    return tuple(int(v) for v in cv2.boundingRect((gray > 10).astype(np.uint8)))


def write_case(name, kind, source_path, a, extra=None):
    d = os.path.join(OUT, name)
    os.makedirs(d, exist_ok=True)
    a["crop"].tofile(os.path.join(d, "crop.u8"))
    a["resized"].tofile(os.path.join(d, "resize.u8"))
    a["clahe"].tofile(os.path.join(d, "clahe.u8"))
    a["tensor"].astype("<f4").tofile(os.path.join(d, "tensor.f32"))
    meta = dict(
        case=name, kind=kind, source=source_path,
        original_wh=[int(a["rgb"].shape[1]), int(a["rgb"].shape[0])],
        crop_box_xywh=list(a["box"]),
        crop_shape_hwc=list(a["crop"].shape), resize_shape_hwc=[224, 224, 3],
        files=dict(crop="crop.u8", resize="resize.u8", clahe="clahe.u8", tensor="tensor.f32"),
        formats="u8 = RGB interleaved row-major uint8; f32 = little-endian float32 224x224x3 (0..1)",
        pipeline="Pipeline A (cv2 %s): gray=RGB2GRAY of RGB image, >10, boundingRect; resize INTER_LINEAR; LAB CLAHE(2.0,8x8) on L; /255" % cv2.__version__,
    )
    if kind == "jpg":
        a["rgb"].tofile(os.path.join(d, "decoded.u8"))
        meta["files"]["decoded"] = "decoded.u8"
        meta["jpeg_note"] = "decoded.u8 = full-size RGB as decoded by libjpeg (cv2.imread) from source.jpg"
    if extra: meta.update(extra)
    json.dump(meta, open(os.path.join(d, "meta.json"), "w"), indent=1)
    print(f"  wrote {name}: original {meta['original_wh']}, crop box {meta['crop_box_xywh']}, sizes crop={a['crop'].nbytes/1e6:.1f} MB")


def main():
    os.makedirs(OUT, exist_ok=True)
    ids = [r["id_code"] for r in csv.DictReader(open(os.path.join(SRC, "labels.csv")))]

    print("== record: how many crop boxes would change if BGR2GRAY (the first, wrong spec) were used instead of RGB2GRAY? (all 40) ==")
    diffs = []
    for i in ids:
        p = os.path.join(SRC, i + ".png")
        b_rgb = box_only(p, cv2.COLOR_RGB2GRAY); b_bgr = box_only(p, cv2.COLOR_BGR2GRAY)
        if b_rgb != b_bgr: diffs.append((i, b_rgb, b_bgr))
    print(f"   images with a different box: {len(diffs)} / 40")
    for i, a, b in diffs: print(f"   {i}: RGB2GRAY={a}  BGR2GRAY={b}")

    print("== PNG goldens (10) ==")
    for i in PNG_IDS:
        p = os.path.join(SRC, i + ".png")
        a = pipeline_a(p)
        write_case("png_" + i, "png", p, a, extra=dict(crop_box_alt_bgr2gray=list(box_only(p, cv2.COLOR_BGR2GRAY))))

    print("== JPEG goldens (5): full size, JPEG q90, written outside the repo ==")
    for i in JPG_IDS:
        d = os.path.join(OUT, "jpg_" + i); os.makedirs(d, exist_ok=True)
        jp = os.path.join(d, "source.jpg")
        ok = cv2.imwrite(jp, cv2.imread(os.path.join(SRC, i + ".png"), cv2.IMREAD_COLOR), [cv2.IMWRITE_JPEG_QUALITY, 90])
        assert ok
        a = pipeline_a(jp)
        write_case("jpg_" + i, "jpg", jp, a, extra=dict(source_png=os.path.join(SRC, i + ".png"),
                                                       crop_box_alt_bgr2gray=list(box_only(jp, cv2.COLOR_BGR2GRAY)),
                                                       jpeg_bytes=os.path.getsize(jp)))
    print("done:", sorted(os.listdir(OUT)))


main()
