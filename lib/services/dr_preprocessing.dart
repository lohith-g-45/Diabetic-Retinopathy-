import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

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
/// reference output (the trainer's pipeline) in isolation.
///
/// Current implementation of every stage: the original app code, unchanged in
/// behaviour (moved here from DrInferenceService so it can be tested).
class DrPreprocessor {
  const DrPreprocessor._();

  static const int inputSize = 224;

  static const double _claheClipLimit = 2.0;
  static const int _claheTileGrid = 8;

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
      var fx = _f32((d + 0.5) * scale - 0.5);
      var si = fx.floor();
      fx = _f32(fx - si);
      if (si < 0) {
        fx = 0;
        si = 0;
      }
      if (si >= srcSize - 1) {
        fx = 0;
        si = srcSize - 1;
      }
      w0[d] = _rint(_f32(_f32(1.0 - fx) * 2048.0));
      w1[d] = _rint(_f32(fx * 2048.0));
      s0[d] = si;
      s1[d] = math.min(si + 1, srcSize - 1);
    }
  }

  // ---- contrast enhancement ---------------------------------------------

  /// Contrast-Limited Adaptive Histogram Equalization applied to the
  /// lightness (HSL-L) channel only, so hue/saturation are preserved.
  static RgbImage clahe(RgbImage input) {
    final image = _toImage(input);
    final w = image.width;
    final h = image.height;
    final tiles = _claheTileGrid;
    final tileW = (w / tiles).ceil();
    final tileH = (h / tiles).ceil();

    // Precompute an HSL lightness map (0-255) for every pixel.
    final lightness = List.generate(h, (_) => List<int>.filled(w, 0));
    final hue = List.generate(h, (_) => List<double>.filled(w, 0));
    final sat = List.generate(h, (_) => List<double>.filled(w, 0));

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        final hsl = _rgbToHsl(p.r / 255.0, p.g / 255.0, p.b / 255.0);
        hue[y][x] = hsl[0];
        sat[y][x] = hsl[1];
        lightness[y][x] = (hsl[2] * 255).round().clamp(0, 255);
      }
    }

    // Build a clipped-histogram lookup table (LUT) per tile.
    final luts = List.generate(tiles, (_) => List<List<int>>.filled(tiles, const []));
    for (int ty = 0; ty < tiles; ty++) {
      for (int tx = 0; tx < tiles; tx++) {
        final x0 = tx * tileW;
        final y0 = ty * tileH;
        final x1 = math.min(x0 + tileW, w);
        final y1 = math.min(y0 + tileH, h);

        final hist = List<int>.filled(256, 0);
        int count = 0;
        for (int y = y0; y < y1; y++) {
          for (int x = x0; x < x1; x++) {
            hist[lightness[y][x]]++;
            count++;
          }
        }

        if (count == 0) {
          luts[ty][tx] = List<int>.generate(256, (i) => i);
          continue;
        }

        final clipLimit = math.max(1, (_claheClipLimit * count / 256).round());
        int excess = 0;
        for (int i = 0; i < 256; i++) {
          if (hist[i] > clipLimit) {
            excess += hist[i] - clipLimit;
            hist[i] = clipLimit;
          }
        }
        final redistribute = excess ~/ 256;
        for (int i = 0; i < 256; i++) {
          hist[i] += redistribute;
        }

        final lut = List<int>.filled(256, 0);
        int cdf = 0;
        for (int i = 0; i < 256; i++) {
          cdf += hist[i];
          lut[i] = (cdf / count * 255).round().clamp(0, 255);
        }
        luts[ty][tx] = lut;
      }
    }

    // Apply each pixel's mapped lightness via bilinear interpolation between
    // its four nearest tile centers, then convert back to RGB.
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final tileX = (x / tileW - 0.5).clamp(0, tiles - 1).toDouble();
        final tileY = (y / tileH - 0.5).clamp(0, tiles - 1).toDouble();

        final tx0 = tileX.floor().clamp(0, tiles - 1);
        final ty0 = tileY.floor().clamp(0, tiles - 1);
        final tx1 = (tx0 + 1).clamp(0, tiles - 1);
        final ty1 = (ty0 + 1).clamp(0, tiles - 1);

        final fx = tileX - tx0;
        final fy = tileY - ty0;

        final l = lightness[y][x];
        final v00 = luts[ty0][tx0][l];
        final v01 = luts[ty0][tx1][l];
        final v10 = luts[ty1][tx0][l];
        final v11 = luts[ty1][tx1][l];

        final top = v00 * (1 - fx) + v01 * fx;
        final bottom = v10 * (1 - fx) + v11 * fx;
        final newL = (top * (1 - fy) + bottom * fy) / 255.0;

        final rgb = _hslToRgb(hue[y][x], sat[y][x], newL.clamp(0.0, 1.0));
        image.setPixelRgb(
          x,
          y,
          (rgb[0] * 255).round().clamp(0, 255),
          (rgb[1] * 255).round().clamp(0, 255),
          (rgb[2] * 255).round().clamp(0, 255),
        );
      }
    }

    return _fromImage(image);
  }

  static List<double> _rgbToHsl(double r, double g, double b) {
    final maxV = math.max(r, math.max(g, b));
    final minV = math.min(r, math.min(g, b));
    final l = (maxV + minV) / 2;

    if (maxV == minV) return [0, 0, l];

    final d = maxV - minV;
    final s = l > 0.5 ? d / (2 - maxV - minV) : d / (maxV + minV);

    double h;
    if (maxV == r) {
      h = (g - b) / d + (g < b ? 6 : 0);
    } else if (maxV == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    h /= 6;

    return [h, s, l];
  }

  static List<double> _hslToRgb(double h, double s, double l) {
    if (s == 0) return [l, l, l];

    double hueToRgb(double p, double q, double t) {
      var tt = t;
      if (tt < 0) tt += 1;
      if (tt > 1) tt -= 1;
      if (tt < 1 / 6) return p + (q - p) * 6 * tt;
      if (tt < 1 / 2) return q;
      if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
      return p;
    }

    final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    final p = 2 * l - q;

    return [
      hueToRgb(p, q, h + 1 / 3),
      hueToRgb(p, q, h),
      hueToRgb(p, q, h - 1 / 3),
    ];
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

  // One-element scratch buffer to round a double to float32, as OpenCV's float
  // arithmetic does.
  static final Float32List _f32Scratch = Float32List(1);

  /// Rounds [v] to the nearest float32 (returned as a double).
  static double _f32(double v) {
    _f32Scratch[0] = v;
    return _f32Scratch[0];
  }

  /// Round half to even, like OpenCV's cvRound / lrint.
  static int _rint(double v) {
    final f = v.floorToDouble();
    final diff = v - f;
    final i = f.toInt();
    if (diff < 0.5) return i;
    if (diff > 0.5) return i + 1;
    return i.isEven ? i : i + 1;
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
