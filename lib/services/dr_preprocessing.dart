import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'opencv_compat.dart';

/// Interleaved 8-bit pixels, row-major (like an OpenCV `uint8` HxWxC array).
/// [channels] is 3 (R,G,B) or 4 (R,G,B,A - the alpha byte is ignored); the
/// decoder's own buffer is used as it is, so a decoded photo is never copied.
class RgbImage {
  RgbImage(this.width, this.height, this.data, {this.channels = 3, this.exifOrientation = 1})
      : assert(channels == 3 || channels == 4),
        assert(data.length == width * height * channels, 'data must be width*height*channels bytes');

  final int width;
  final int height;
  final Uint8List data;
  final int channels;

  /// EXIF orientation (1 = upright) found in the file; the pixels are NOT rotated.
  final int exifOrientation;
}

/// A crop rectangle in source pixels (x, y = top-left; width/height > 0).
class CropBox {
  const CropBox(this.x, this.y, this.width, this.height);

  final int x;
  final int y;
  final int width;
  final int height;

  int get right => x + width;
  int get bottom => y + height;

  @override
  bool operator ==(Object other) =>
      other is CropBox && other.x == x && other.y == y && other.width == width && other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);

  @override
  String toString() => 'CropBox(x=$x, y=$y, w=$width, h=$height)';
}

/// What the app needs from one preprocessing run.
class PreprocessResult {
  const PreprocessResult(this.tensor, this.box, {this.sourceWidth = 0, this.sourceHeight = 0, this.exifOrientation = 1});

  /// Model input: 224*224*3 float32, 0-1, row-major RGB.
  final Float32List tensor;

  /// The crop box that was used, in source pixels.
  final CropBox box;

  /// Diagnostics: size of the decoded photo and its EXIF orientation (1 = upright).
  final int sourceWidth;
  final int sourceHeight;
  final int exifOrientation;
}
/// Every intermediate result of one preprocessing run, so each stage can be
/// checked on its own against reference output.
class PreprocessStages {
  PreprocessStages({
    required this.decoded,
    required this.box,
    required this.cropped,
    required this.resized,
    required this.clahe,
    required this.tensor,
  });

  final RgbImage decoded;
  final CropBox box;
  final RgbImage cropped;
  final RgbImage resized;

  /// After contrast enhancement, still 0-255 (before scaling).
  final RgbImage clahe;

  /// Model input: 224*224*3 float32, 0-1, row-major RGB.
  final Float32List tensor;
}

/// Offline image preprocessing for the on-device DR model:
///   decode -> crop black border -> resize 224x224 -> contrast enhancement
///   (CLAHE) -> scale to 0-1.
///
/// The stages are separate functions so that each one can be tested against
/// reference output (the trainer's pipeline, run with OpenCV) in isolation.
/// Every stage reproduces OpenCV's own 8-bit arithmetic - see
/// docs/offline_preprocessing_notes.md for what matches exactly and what does not.
///
/// The app uses [preprocessFile] (runs on a background isolate, makes no
/// full-size copy of the photo). [run] / [runDecoded] keep every intermediate
/// for tests and are not used by the app.
class DrPreprocessor {
  const DrPreprocessor._();

  static const int inputSize = 224;

  /// Whole pipeline, keeping every intermediate.
  static PreprocessStages run(Uint8List fileBytes) => runDecoded(decode(fileBytes));

  /// Same, starting from already decoded pixels.
  static PreprocessStages runDecoded(RgbImage decoded) {
    final box = findCropBox(decoded);
    final cropped = crop(decoded, box);
    final resized = applyOrientation(resize(cropped), decoded.exifOrientation);
    final enhanced = clahe(resized);
    return PreprocessStages(
      decoded: decoded,
      box: box,
      cropped: cropped,
      resized: resized,
      clahe: enhanced,
      tensor: toTensor(enhanced),
    );
  }

  /// The app's path: no intermediate full-size copies (the crop is read in place
  /// by the resize), and the box is returned for diagnostics.
  static PreprocessResult preprocessDecoded(RgbImage decoded) {
    final box = findCropBox(decoded);
    final resized = applyOrientation(resizeRegion(decoded, box), decoded.exifOrientation);
    return PreprocessResult(
      toTensor(clahe(resized)),
      box,
      sourceWidth: decoded.width,
      sourceHeight: decoded.height,
      exifOrientation: decoded.exifOrientation,
    );
  }

  static PreprocessResult preprocessBytes(Uint8List fileBytes) => preprocessDecoded(decode(fileBytes));

  /// Reads [path] and runs the whole pipeline on a background isolate, so the
  /// decode and the pixel loops never block the UI thread. The file is read
  /// inside the isolate (no copy of the file bytes is sent across). Throws a
  /// [FormatException] if the file is not a decodable image.
  static Future<PreprocessResult> preprocessFile(String path) {
    return Isolate.run(() => preprocessBytes(File(path).readAsBytesSync()));
  }
  // ---- decode ------------------------------------------------------------

  /// Decodes a JPEG/PNG/... file into 8-bit RGB. Throws if it cannot be decoded.
  static RgbImage decode(Uint8List fileBytes) {
    var decoded = img.decodeImage(fileBytes);
    if (decoded == null) {
      throw const FormatException('Could not decode image');
    }
    // The EXIF rotation (which OpenCV's imread applies) is NOT applied to the
    // full-size pixels - that would need a second full-size copy. Rotating and
    // flipping commute exactly with the crop box and with a bilinear resize to
    // a square, so it is applied to the small 224x224 result instead.
    final orientation = decoded.exif.imageIfd.hasOrientation ? (decoded.exif.imageIfd.orientation ?? 1) : 1;
    // Normal case (JPEG, 8-bit PNG): use the decoder's buffer as it is.
    // Anything unusual (palette, grayscale, 16-bit, ...) is converted once.
    if (decoded.hasPalette ||
        decoded.format != img.Format.uint8 ||
        (decoded.numChannels != 3 && decoded.numChannels != 4)) {
      decoded = decoded.convert(format: img.Format.uint8, numChannels: 3);
    }
    return RgbImage(
      decoded.width,
      decoded.height,
      decoded.toUint8List(),
      channels: decoded.numChannels,
      exifOrientation: orientation,
    );
  }

  /// Applies an EXIF orientation (1-8) to an image. Used on the small
  /// 224x224 result only.
  static RgbImage applyOrientation(RgbImage image, int orientation) {
    if (orientation < 2 || orientation > 8) return image;
    final small = _toImage(image);
    small.exif.imageIfd.orientation = orientation;
    return _fromImage(img.bakeOrientation(small));
  }

  // ---- crop --------------------------------------------------------------

  /// The box around the non-black part of the photo, exactly as OpenCV would
  /// compute it:
  ///
  ///     gray = cv2.cvtColor(rgb, COLOR_RGB2GRAY)      // 8-bit, fixed point
  ///     box  = cv2.boundingRect(gray > 10)
  ///
  /// Every pixel of the full-resolution image is considered (the box can be set
  /// by a few isolated specks in the border), but no copy of the image or of the
  /// mask is made, and most of the black border is never visited:
  ///  * the first and last rows that contain a pixel above the threshold are
  ///    found by scanning rows from the top and from the bottom;
  ///  * for the rows in between, only the columns left of the current left edge
  ///    and right of the current right edge are checked, since only a pixel
  ///    outside the current box can enlarge it.
  /// The result is identical to scanning every pixel.
  ///
  /// If no pixel is above the threshold (an all-black image) the whole image is
  /// returned, so the app keeps working where OpenCV would produce an empty box.
  static CropBox findCropBox(RgbImage image) {
    const int threshold = 10;
    final w = image.width;
    final h = image.height;
    final ch = image.channels;
    final d = image.data;

    // cv2's 8-bit RGB2GRAY: (R*9798 + G*19235 + B*3735 + 16384) >> 15
    bool hit(int i) => ((d[i] * 9798 + d[i + 1] * 19235 + d[i + 2] * 3735 + 16384) >> 15) > threshold;

    // First hit from the left / from the right in one row (or -1).
    int firstFromLeft(int row, int stopBefore) {
      for (var x = 0; x < stopBefore; x++) {
        if (hit((row + x) * ch)) return x;
      }
      return -1;
    }

    int firstFromRight(int row, int stopAfter) {
      for (var x = w - 1; x > stopAfter; x--) {
        if (hit((row + x) * ch)) return x;
      }
      return -1;
    }

    // Top: first row with any hit.
    var top = -1;
    var minX = w;
    var maxX = -1;
    for (var y = 0; y < h; y++) {
      final row = y * w;
      final l = firstFromLeft(row, w);
      if (l >= 0) {
        top = y;
        minX = l;
        maxX = firstFromRight(row, l - 1); // >= l because pixel l is a hit
        break;
      }
    }
    if (top < 0) return CropBox(0, 0, w, h); // nothing above the threshold

    // Bottom: last row with any hit (scan up from the bottom).
    var bottom = top;
    for (var y = h - 1; y > top; y--) {
      final row = y * w;
      final l = firstFromLeft(row, w);
      if (l >= 0) {
        bottom = y;
        if (l < minX) minX = l;
        final r = firstFromRight(row, l - 1);
        if (r > maxX) maxX = r;
        break;
      }
    }

    // Rows in between can only widen the box sideways.
    for (var y = top + 1; y < bottom; y++) {
      final row = y * w;
      final l = firstFromLeft(row, minX);
      if (l >= 0) minX = l;
      final r = firstFromRight(row, maxX);
      if (r >= 0) maxX = r;
    }

    return CropBox(minX, top, maxX - minX + 1, bottom - top + 1);
  }

  /// Copies the [box] region (clamped to the image) into a new RGB image.
  static RgbImage crop(RgbImage image, CropBox box) {
    final x = box.x.clamp(0, image.width - 1);
    final y = box.y.clamp(0, image.height - 1);
    final w = math.min(box.width, image.width - x);
    final h = math.min(box.height, image.height - y);
    final ch = image.channels;
    final out = Uint8List(w * h * 3);
    if (ch == 3) {
      for (var row = 0; row < h; row++) {
        final src = ((y + row) * image.width + x) * 3;
        out.setRange(row * w * 3, (row + 1) * w * 3, image.data, src);
      }
    } else {
      var o = 0;
      for (var row = 0; row < h; row++) {
        var s = ((y + row) * image.width + x) * ch;
        for (var col = 0; col < w; col++, s += ch) {
          out[o++] = image.data[s];
          out[o++] = image.data[s + 1];
          out[o++] = image.data[s + 2];
        }
      }
    }
    return RgbImage(w, h, out);
  }

  // ---- resize ------------------------------------------------------------

  /// `cv2.resize(image, (224, 224))` - INTER_LINEAR, 8-bit - of the whole image.
  static RgbImage resize(RgbImage image) => resizeRegion(image, CropBox(0, 0, image.width, image.height));

  /// The same resize applied to just the [box] region of [image], reading the
  /// region in place (no cropped copy is made).
  ///
  /// This follows OpenCV's own 8-bit arithmetic, so the output matches it:
  ///  * source position of output pixel d: `(d + 0.5) * scale - 0.5` (half-pixel
  ///    centres, float32), no antialiasing - it just blends the 2 x 2 neighbours;
  ///  * the two blend weights are `rint(w * 2048)` (11-bit fixed point);
  ///  * rows are blended horizontally into integers first, then vertically with
  ///    OpenCV's vectorised formula `((b0 * (h0 >> 4)) >> 16) + ((b1 * (h1 >> 4)) >> 16)`
  ///    followed by `(t + 2) >> 2` (this is what x86 builds of OpenCV compute).
  static RgbImage resizeRegion(RgbImage image, CropBox box) {
    final sw = box.width;
    final sh = box.height;
    final ch = image.channels;
    final src = image.data;
    final stride = image.width * ch;

    final xs = Int32List(inputSize), xs1 = Int32List(inputSize), xa0 = Int32List(inputSize), xa1 = Int32List(inputSize);
    final ys = Int32List(inputSize), ys1 = Int32List(inputSize), ya0 = Int32List(inputSize), ya1 = Int32List(inputSize);
    _resizeCoefficients(sw, xs, xs1, xa0, xa1);
    _resizeCoefficients(sh, ys, ys1, ya0, ya1);

    // Horizontal pass for one source row into [dst] (inputSize * 3 integers).
    void horizontal(int sourceRow, Int32List dst) {
      final rowStart = (box.y + sourceRow) * stride + box.x * ch;
      var o = 0;
      for (var x = 0; x < inputSize; x++) {
        final p0 = rowStart + xs[x] * ch;
        final p1 = rowStart + xs1[x] * ch;
        final a0 = xa0[x], a1 = xa1[x];
        dst[o++] = src[p0] * a0 + src[p1] * a1;
        dst[o++] = src[p0 + 1] * a0 + src[p1 + 1] * a1;
        dst[o++] = src[p0 + 2] * a0 + src[p1 + 2] * a1;
      }
    }

    final out = Uint8List(inputSize * inputSize * 3);
    final h0 = Int32List(inputSize * 3);
    final h1 = Int32List(inputSize * 3);
    var o = 0;
    for (var y = 0; y < inputSize; y++) {
      horizontal(ys[y], h0);
      horizontal(ys1[y], h1);
      final b0 = ya0[y], b1 = ya1[y];
      for (var i = 0; i < inputSize * 3; i++) {
        final t = ((b0 * (h0[i] >> 4)) >> 16) + ((b1 * (h1[i] >> 4)) >> 16);
        final v = (t + 2) >> 2;
        out[o++] = v < 0 ? 0 : (v > 255 ? 255 : v);
      }
    }
    return RgbImage(inputSize, inputSize, out);
  }

  /// OpenCV's per-axis interpolation table for resizing [srcSize] samples to
  /// [inputSize]: first source index, second source index, and the two weights.
  static void _resizeCoefficients(int srcSize, Int32List s0, Int32List s1, Int32List w0, Int32List w1) {
    final scale = srcSize / inputSize; // double, like OpenCV
    for (var d = 0; d < inputSize; d++) {
      var fx = f32((d + 0.5) * scale - 0.5);
      var si = fx.floor();
      fx = f32(fx - si);
      if (si < 0) {
        fx = 0;
        si = 0;
      }
      if (si >= srcSize - 1) {
        fx = 0;
        si = srcSize - 1;
      }
      w0[d] = rint(f32(f32(1.0 - fx) * 2048.0));
      w1[d] = rint(f32(fx * 2048.0));
      s0[d] = si;
      s1[d] = math.min(si + 1, srcSize - 1);
    }
  }

  // ---- contrast enhancement ---------------------------------------------

  /// Contrast enhancement exactly as the trainer does it:
  ///
  ///     lab = cv2.cvtColor(rgb, COLOR_RGB2LAB)
  ///     lab[..., 0] = cv2.createCLAHE(clipLimit=2.0, tileGridSize=(8, 8)).apply(lab[..., 0])
  ///     rgb = cv2.cvtColor(lab, COLOR_LAB2RGB)
  ///
  /// i.e. CLAHE on the L channel of the LAB image only.
  static RgbImage clahe(RgbImage input) {
    final w = input.width;
    final h = input.height;
    final lab = OpenCvLab.rgbToLab(input.data);
    final l = Uint8List(w * h);
    for (var i = 0; i < l.length; i++) {
      l[i] = lab[i * 3];
    }
    final enhanced = OpenCvClahe.apply(l, w, h, clipLimit: 2.0, tiles: 8);
    for (var i = 0; i < enhanced.length; i++) {
      lab[i * 3] = enhanced[i];
    }
    return RgbImage(w, h, OpenCvLab.labToRgb(lab));
  }
  // ---- scaling -----------------------------------------------------------

  /// 0-255 bytes -> 0-1 float32, same row-major RGB layout.
  static Float32List toTensor(RgbImage image) {
    final out = Float32List(image.data.length);
    for (var i = 0; i < out.length; i++) {
      out[i] = image.data[i] / 255.0;
    }
    return out;
  }

  // ---- helpers -----------------------------------------------------------

  static RgbImage _fromImage(img.Image image) {
    final w = image.width;
    final h = image.height;
    final out = Uint8List(w * h * 3);
    var o = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        out[o++] = p.r.toInt().clamp(0, 255);
        out[o++] = p.g.toInt().clamp(0, 255);
        out[o++] = p.b.toInt().clamp(0, 255);
      }
    }
    return RgbImage(w, h, out);
  }

  static img.Image _toImage(RgbImage image) {
    return img.Image.fromBytes(
      width: image.width,
      height: image.height,
      bytes: Uint8List.fromList(image.data).buffer,
      numChannels: 3,
    );
  }
}
