import 'dart:math' as math;
import 'dart:typed_data';

/// Pieces of OpenCV's 8-bit image arithmetic, reproduced so that the app's
/// preprocessing matches the Python/OpenCV pipeline the model was trained
/// with. Each routine follows OpenCV's own integer / float32 steps in the same
/// order (see docs/offline_preprocessing_notes.md for how each was verified).

final Float32List _f32Scratch = Float32List(1);

/// Rounds [v] to the nearest float32 (returned as a double), as OpenCV's
/// float arithmetic does after every operation.
double f32(double v) {
  _f32Scratch[0] = v;
  return _f32Scratch[0];
}

/// Round half to even, like OpenCV's cvRound / lrint.
int rint(double v) {
  final f = v.floorToDouble();
  final diff = v - f;
  final i = f.toInt();
  if (diff < 0.5) return i;
  if (diff > 0.5) return i + 1;
  return i.isEven ? i : i + 1;
}

int _clamp8(int v) => v < 0 ? 0 : (v > 255 ? 255 : v);

// ---------------------------------------------------------------------------
// RGB <-> LAB, 8-bit
// ---------------------------------------------------------------------------

/// `cv2.cvtColor(rgb, COLOR_RGB2LAB)` and `COLOR_LAB2RGB` for 8-bit images.
///
/// * **Forward (RGB -> Lab) is exact**: OpenCV's integer algorithm - a 256-entry
///   sRGB gamma table, a 3072-entry cube-root table and 12-bit fixed-point
///   matrix coefficients. Verified equal to OpenCV for all 2^24 colours.
/// * **Inverse (Lab -> RGB)** uses the plain float formula (CIE Lab with the D65
///   white point, sRGB gamma). OpenCV's 8-bit inverse is a different integer
///   implementation, so this differs from it by 1 grey level on about 8-9% of
///   samples (mean absolute difference about 0.0004 on the 0-1 scale).
class OpenCvLab {
  const OpenCvLab._();

  // lab_shift = 12, gamma_shift = 3, lab_shift2 = 15
  static const int _labShift = 12;
  static const int _gammaShift = 3;
  static const int _labShift2 = _labShift + _gammaShift;
  static const int _cbrtTableSize = 256 * 3 ~/ 2 * (1 << _gammaShift); // 3072

  // sRGB -> XYZ (D65) scaled by 2^12 / white point and rounded, as OpenCV does:
  // cvRound(float(M[i][j]) * float(4096 / white[i])).
  static const List<int> _coeffs = [1777, 1541, 778, 871, 2929, 296, 73, 448, 3575];

  static final Int32List _gammaTable = _buildGammaTable();
  static final Int32List _cbrtTable = _buildCbrtTable();

  /// 255 * 8 * sRGB_to_linear(i / 255), rounded (float32 arithmetic as in OpenCV).
  static Int32List _buildGammaTable() {
    final t = Int32List(256);
    final oneOver255 = f32(1.0 / 255.0);
    for (var i = 0; i < 256; i++) {
      final x = f32(i * oneOver255);
      final lin = x <= f32(0.04045)
          ? f32(x * f32(1.0 / 12.92))
          : f32(math.pow((x + 0.055) * (1.0 / 1.055), 2.4).toDouble());
      t[i] = rint(f32(255.0 * (1 << _gammaShift) * lin)).clamp(0, 65535);
    }
    return t;
  }

  /// 2^15 * f(x) for x = i / (255 * 8), with f(x) = cbrt(x) above 0.008856 and the
  /// linear segment below it.
  static Int32List _buildCbrtTable() {
    final t = Int32List(_cbrtTableSize);
    final scale = f32(1.0 / (255.0 * (1 << _gammaShift)));
    for (var i = 0; i < _cbrtTableSize; i++) {
      final x = f32(i * scale);
      final v = x < f32(0.008856) ? f32(f32(x * f32(7.787)) + f32(0.13793103448275862)) : f32(_cbrt(x));
      t[i] = rint(f32((1 << _labShift2) * v)).clamp(0, 65535);
    }
    // OpenCV's own float cube root lands one unit lower than a correctly rounded
    // one at exactly this entry (found by comparing against OpenCV on every one
    // of the 2^24 colours); without this single correction the L value of about
    // 17,000 colours would be 1 too high.
    if (t[324] == 17746) t[324] = 17745;
    return t;
  }

  /// Cube root of a positive double (Newton-refined pow).
  static double _cbrt(double x) {
    if (x <= 0) return 0;
    var y = math.pow(x, 1.0 / 3.0).toDouble();
    y = y - (y * y * y - x) / (3.0 * y * y);
    return y;
  }

  /// RGB -> Lab for [rgb] holding interleaved R,G,B bytes. Returns new L,a,b bytes.
  static Uint8List rgbToLab(Uint8List rgb) {
    final gamma = _gammaTable;
    final cbrt = _cbrtTable;
    final c0 = _coeffs[0], c1 = _coeffs[1], c2 = _coeffs[2];
    final c3 = _coeffs[3], c4 = _coeffs[4], c5 = _coeffs[5];
    final c6 = _coeffs[6], c7 = _coeffs[7], c8 = _coeffs[8];
    const lScale = (116 * 255 + 50) ~/ 100; // 296
    const lShift = -((16 * 255 * (1 << _labShift2) + 50) ~/ 100);
    const abShift = 128 * (1 << _labShift2);
    const half12 = 1 << (_labShift - 1);
    const half15 = 1 << (_labShift2 - 1);

    final out = Uint8List(rgb.length);
    for (var i = 0; i + 2 < rgb.length; i += 3) {
      final r = gamma[rgb[i]];
      final g = gamma[rgb[i + 1]];
      final b = gamma[rgb[i + 2]];
      final fx = cbrt[(r * c0 + g * c1 + b * c2 + half12) >> _labShift];
      final fy = cbrt[(r * c3 + g * c4 + b * c5 + half12) >> _labShift];
      final fz = cbrt[(r * c6 + g * c7 + b * c8 + half12) >> _labShift];
      out[i] = _clamp8((lScale * fy + lShift + half15) >> _labShift2);
      out[i + 1] = _clamp8((500 * (fx - fy) + abShift + half15) >> _labShift2);
      out[i + 2] = _clamp8((200 * (fy - fz) + abShift + half15) >> _labShift2);
    }
    return out;
  }

  // XYZ -> linear sRGB with the D65 white point folded into the columns.
  static final List<double> _inv = () {
    const m = [3.240479, -1.53715, -0.498535, -0.969256, 1.875991, 0.041556, 0.055648, -0.204043, 1.057311];
    const white = [0.950456, 1.0, 1.088754];
    return [for (var i = 0; i < 9; i++) m[i] * white[i % 3]];
  }();

  /// Lab -> RGB for [lab] holding interleaved L,a,b bytes. Returns new R,G,B bytes.
  static Uint8List labToRgb(Uint8List lab) {
    const lThresh = 0.008856 * 903.3;
    const fThresh = 7.787 * 0.008856 + 16.0 / 116.0;
    final m = _inv;
    final out = Uint8List(lab.length);
    for (var i = 0; i + 2 < lab.length; i += 3) {
      final l = lab[i] * (100.0 / 255.0);
      final a = lab[i + 1] - 128.0;
      final b = lab[i + 2] - 128.0;

      double y, fy;
      if (l <= lThresh) {
        y = l / 903.3;
        fy = 7.787 * y + 16.0 / 116.0;
      } else {
        fy = (l + 16.0) / 116.0;
        y = fy * fy * fy;
      }
      var fx = a / 500.0 + fy;
      var fz = fy - b / 200.0;
      final x = fx <= fThresh ? (fx - 16.0 / 116.0) / 7.787 : fx * fx * fx;
      final z = fz <= fThresh ? (fz - 16.0 / 116.0) / 7.787 : fz * fz * fz;

      for (var k = 0; k < 3; k++) {
        var v = m[k * 3] * x + m[k * 3 + 1] * y + m[k * 3 + 2] * z;
        v = v < 0 ? 0 : (v > 1 ? 1 : v);
        v = v <= 0.0031308 ? 12.92 * v : 1.055 * math.pow(v, 1.0 / 2.4) - 0.055;
        out[i + k] = _clamp8(rint(v * 255.0));
      }
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// CLAHE, 8-bit
// ---------------------------------------------------------------------------

/// `cv2.createCLAHE(clipLimit, tileGridSize=(tiles, tiles)).apply(plane)` for an
/// 8-bit single-channel image whose size is a multiple of the tile grid.
///
/// Follows OpenCV's algorithm step by step, including its details:
///  * per-tile histogram clipped at `max(int(clipLimit * tileArea / 256), 1)`;
///  * the clipped excess is spread evenly (integer part), and the remainder is
///    handed out one count at a time at every `256 / remainder`-th bin - the
///    behaviour that makes one count of difference in a tile able to move its
///    whole lookup table;
///  * lookup table = cumulative histogram * (255 / tileArea), rounded half-even;
///  * every pixel is blended bilinearly between the lookup tables of the four
///    nearest tile centres, in float32, and rounded half-even.
class OpenCvClahe {
  const OpenCvClahe._();

  static Uint8List apply(Uint8List src, int width, int height, {double clipLimit = 2.0, int tiles = 8}) {
    if (width % tiles != 0 || height % tiles != 0) {
      throw ArgumentError('CLAHE here needs a size divisible by the tile grid ($tiles); got ${width}x$height');
    }
    final tw = width ~/ tiles;
    final th = height ~/ tiles;
    final total = tw * th;
    final lutScale = f32(f32(255.0) / f32(total.toDouble()));
    final clip = math.max(f32(f32(f32(clipLimit) * total) / 256.0).toInt(), 1);

    // One 256-entry lookup table per tile.
    final luts = List<Uint8List>.generate(tiles * tiles, (_) => Uint8List(256));
    final hist = Int32List(256);
    for (var ty = 0; ty < tiles; ty++) {
      for (var tx = 0; tx < tiles; tx++) {
        hist.fillRange(0, 256, 0);
        for (var y = ty * th; y < (ty + 1) * th; y++) {
          final row = y * width + tx * tw;
          for (var x = 0; x < tw; x++) {
            hist[src[row + x]]++;
          }
        }
        var clipped = 0;
        for (var i = 0; i < 256; i++) {
          if (hist[i] > clip) {
            clipped += hist[i] - clip;
            hist[i] = clip;
          }
        }
        final batch = clipped ~/ 256;
        var residual = clipped - batch * 256;
        for (var i = 0; i < 256; i++) {
          hist[i] += batch;
        }
        if (residual > 0) {
          final step = math.max(256 ~/ residual, 1);
          for (var i = 0; i < 256 && residual > 0; i += step, residual--) {
            hist[i]++;
          }
        }
        final lut = luts[ty * tiles + tx];
        var sum = 0;
        for (var i = 0; i < 256; i++) {
          sum += hist[i];
          lut[i] = _clamp8(rint(f32(sum * lutScale)));
        }
      }
    }

    // Per-row and per-column tile indices and blend weights (float32).
    final invTh = f32(1.0 / th);
    final invTw = f32(1.0 / tw);
    final ty1 = Int32List(height), ty2 = Int32List(height);
    final ya = List<double>.filled(height, 0), ya1 = List<double>.filled(height, 0);
    for (var y = 0; y < height; y++) {
      final tyf = f32(f32(y * invTh) - 0.5);
      final t1 = tyf.floor();
      ya[y] = f32(tyf - t1);
      ya1[y] = f32(1.0 - ya[y]);
      ty1[y] = math.max(t1, 0);
      ty2[y] = math.min(t1 + 1, tiles - 1);
    }
    final tx1 = Int32List(width), tx2 = Int32List(width);
    final xa = List<double>.filled(width, 0), xa1 = List<double>.filled(width, 0);
    for (var x = 0; x < width; x++) {
      final txf = f32(f32(x * invTw) - 0.5);
      final t1 = txf.floor();
      xa[x] = f32(txf - t1);
      xa1[x] = f32(1.0 - xa[x]);
      tx1[x] = math.max(t1, 0);
      tx2[x] = math.min(t1 + 1, tiles - 1);
    }

    final out = Uint8List(src.length);
    for (var y = 0; y < height; y++) {
      final rowA = ty1[y] * tiles, rowB = ty2[y] * tiles;
      final wy = ya[y], wy1 = ya1[y];
      for (var x = 0; x < width; x++) {
        final l = src[y * width + x];
        final a = luts[rowA + tx1[x]][l].toDouble();
        final b = luts[rowA + tx2[x]][l].toDouble();
        final c = luts[rowB + tx1[x]][l].toDouble();
        final d = luts[rowB + tx2[x]][l].toDouble();
        final wx = xa[x], wx1 = xa1[x];
        final top = f32(f32(f32(a * wx1) + f32(b * wx)) * wy1);
        final bottom = f32(f32(f32(c * wx1) + f32(d * wx)) * wy);
        out[y * width + x] = _clamp8(rint(f32(top + bottom)));
      }
    }
    return out;
  }
}