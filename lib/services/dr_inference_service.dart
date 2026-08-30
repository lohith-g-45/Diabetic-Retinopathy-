import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class DrPrediction {
  DrPrediction({required this.label, required this.confidence});

  final String label; // 'No DR' or 'Referable DR'
  // Confidence in the PREDICTED label (0.0-1.0), not the raw model output.
  // The model's raw sigmoid output is always P(Referable DR) — for a "No DR"
  // prediction that raw value is <0.5, so displaying it unconverted would
  // show a low percentage for a confident "No DR" call. This is P(label).
  final double confidence;
}

/// Runs the on-device MobileNetV2 DR classifier. Preprocessing here is a
/// best-effort Dart port of the training pipeline as described by the
/// model's trainer: crop the black fundus border -> resize to 224x224 ->
/// CLAHE contrast enhancement -> 0-1 normalization.
///
/// The CLAHE clip limit and tile grid size are NOT stored in the .tflite
/// file (no such metadata exists in a compiled model) — 2.0 / 8x8 are
/// standard OpenCV defaults used here as a best guess. If predictions look
/// systematically off, confirm the exact values with the trainer.
class DrInferenceService {
  DrInferenceService._internal();
  static final DrInferenceService instance = DrInferenceService._internal();

  static const String modelVersion = 'mobilenetv2-aptos-v1';
  static const String modelAsset = 'assets/models/dr_model.tflite';
  static const int inputSize = 224;
  static const double threshold = 0.5;

  static const double _claheClipLimit = 2.0;
  static const int _claheTileGrid = 8;

  Interpreter? _interpreter;

  Future<Interpreter> _getInterpreter() async {
    return _interpreter ??= await Interpreter.fromAsset(modelAsset);
  }

  Future<DrPrediction> predict(String imagePath) async {
    final bytes = await File(imagePath).readAsBytes();
    var image = img.decodeImage(bytes);
    if (image == null) {
      throw Exception('Could not decode image at $imagePath');
    }

    image = _cropToContent(image);
    image = img.copyResize(
      image,
      width: inputSize,
      height: inputSize,
      interpolation: img.Interpolation.linear,
    );
    image = _applyClahe(image);

    final input = _imageToInputTensor(image);
    final output = [List.filled(1, 0.0)];

    final interpreter = await _getInterpreter();
    interpreter.run(input, output);

    final rawDrProbability = output[0][0];
    final isReferableDr = rawDrProbability > threshold;
    final label = isReferableDr ? 'Referable DR' : 'No DR';
    // Reorient the raw P(DR) into P(predicted label): for "No DR", that's
    // the complement, not the raw value itself.
    final confidence = isReferableDr ? rawDrProbability : 1.0 - rawDrProbability;
    return DrPrediction(label: label, confidence: confidence);
  }

  /// Crops the black rectangular padding around the circular fundus photo.
  /// Boundary detection runs on a small downscaled copy for speed, then the
  /// resulting box is scaled back up and applied to the full-resolution
  /// image for a sharp crop.
  img.Image _cropToContent(img.Image original, {int tolerance = 7}) {
    const workingMaxDim = 400;
    final longSide = math.max(original.width, original.height);
    final scale = longSide > workingMaxDim ? workingMaxDim / longSide : 1.0;

    final small = scale < 1.0
        ? img.copyResize(
            original,
            width: (original.width * scale).round(),
            height: (original.height * scale).round(),
          )
        : original;

    int minX = small.width, minY = small.height, maxX = 0, maxY = 0;
    bool found = false;

    for (int y = 0; y < small.height; y++) {
      for (int x = 0; x < small.width; x++) {
        final p = small.getPixel(x, y);
        final gray = (p.r + p.g + p.b) / 3;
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
      return original; // nothing detected — avoid a degenerate crop
    }

    final inverseScale = 1.0 / scale;
    final x0 = (minX * inverseScale).floor().clamp(0, original.width - 1);
    final y0 = (minY * inverseScale).floor().clamp(0, original.height - 1);
    final x1 = (maxX * inverseScale).ceil().clamp(x0 + 1, original.width);
    final y1 = (maxY * inverseScale).ceil().clamp(y0 + 1, original.height);

    return img.copyCrop(original, x: x0, y: y0, width: x1 - x0, height: y1 - y0);
  }

  /// Contrast-Limited Adaptive Histogram Equalization applied to the
  /// lightness (HSL-L) channel only, so hue/saturation — the diagnostically
  /// meaningful color of the retina — are preserved.
  img.Image _applyClahe(img.Image image) {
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

    // Apply each pixel's mapped lightness via bilinear interpolation
    // between its four nearest tile centers, then convert back to RGB.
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

    return image;
  }

  List<double> _rgbToHsl(double r, double g, double b) {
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

  List<double> _hslToRgb(double h, double s, double l) {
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

  List<List<List<List<double>>>> _imageToInputTensor(img.Image image) {
    return [
      List.generate(inputSize, (y) {
        return List.generate(inputSize, (x) {
          final p = image.getPixel(x, y);
          return [p.r / 255.0, p.g / 255.0, p.b / 255.0];
        });
      }),
    ];
  }
}
