import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Interleaved 8-bit RGB pixels, row-major (like an OpenCV `uint8` HxWx3 array).
class RgbImage {
  RgbImage(this.width, this.height, this.data)
      : assert(data.length == width * height * 3, 'data must be width*height*3 bytes');

  final int width;
  final int height;
  final Uint8List data;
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
  static PreprocessStages run(Uint8List fileBytes) {
    final decoded = decode(fileBytes);
    final box = findCropBox(decoded);
    final cropped = crop(decoded, box);
    final resized = resize(cropped);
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
    final decoded = img.decodeImage(fileBytes);
    if (decoded == null) {
      throw const FormatException('Could not decode image');
    }
    // Apply the EXIF rotation (as OpenCV's imread does, and as the previous
    // code did inside its resize step) before anything else looks at the pixels.
    return _fromImage(img.bakeOrientation(decoded));
  }

  // ---- crop --------------------------------------------------------------

  /// Finds the box around the non-black part of the photo (the fundus disc),
  /// ignoring the black border.
  ///
  /// Boundary detection runs on a small nearest-neighbour copy (long side 400)
  /// for speed; a pixel counts as content if its mean of R,G,B is above 7. The
  /// box is then scaled back up to full resolution.
  static CropBox findCropBox(RgbImage image, {int tolerance = 7}) {
    const workingMaxDim = 400;
    final width = image.width;
    final height = image.height;
    final longSide = math.max(width, height);
    final scale = longSide > workingMaxDim ? workingMaxDim / longSide : 1.0;

    final smallW = scale < 1.0 ? _roundHalfUp(width * scale) : width;
    final smallH = scale < 1.0 ? _roundHalfUp(height * scale) : height;

    int minX = smallW, minY = smallH, maxX = 0, maxY = 0;
    var found = false;
    final data = image.data;

    for (var y = 0; y < smallH; y++) {
      final srcY = scale < 1.0 ? (y * height) ~/ smallH : y;
      final rowStart = srcY * width * 3;
      for (var x = 0; x < smallW; x++) {
        final srcX = scale < 1.0 ? (x * width) ~/ smallW : x;
        final i = rowStart + srcX * 3;
        final gray = (data[i] + data[i + 1] + data[i + 2]) / 3;
        if (gray > tolerance) {
          found = true;
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }

    if (!found || maxX <= minX || maxY <= minY) {
      return CropBox(0, 0, width, height); // nothing detected - keep everything
    }

    final inverseScale = 1.0 / scale;
    final x0 = (minX * inverseScale).floor().clamp(0, width - 1);
    final y0 = (minY * inverseScale).floor().clamp(0, height - 1);
    final x1 = (maxX * inverseScale).ceil().clamp(x0 + 1, width);
    final y1 = (maxY * inverseScale).ceil().clamp(y0 + 1, height);
    return CropBox(x0, y0, x1 - x0, y1 - y0);
  }

  /// Copies the [box] region (clamped to the image).
  static RgbImage crop(RgbImage image, CropBox box) {
    final x = box.x.clamp(0, image.width - 1);
    final y = box.y.clamp(0, image.height - 1);
    final w = math.min(box.width, image.width - x);
    final h = math.min(box.height, image.height - y);
    final out = Uint8List(w * h * 3);
    for (var row = 0; row < h; row++) {
      final src = ((y + row) * image.width + x) * 3;
      out.setRange(row * w * 3, (row + 1) * w * 3, image.data, src);
    }
    return RgbImage(w, h, out);
  }

  // ---- resize ------------------------------------------------------------

  /// Resizes to 224x224 with the `image` package's bilinear ("linear").
  static RgbImage resize(RgbImage image) {
    final resized = img.copyResize(
      _toImage(image),
      width: inputSize,
      height: inputSize,
      interpolation: img.Interpolation.linear,
    );
    return _fromImage(resized);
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

  /// Dart's `num.round()` (half away from zero) for non-negative values.
  static int _roundHalfUp(double v) => v.round();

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
