// RGB <-> LAB (8-bit) compared with OpenCV, using synthetic colours only.
// Goldens live outside the repo in D:\test_goldens\_lab (made by test/tools/make_lab_goldens.py);
// the tests skip with a clear message when that folder is missing.
@Tags(['golden'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/services/opencv_compat.dart';

final Directory _dir = Directory(r'D:\test_goldens\_lab');
final String? _skip = _dir.existsSync()
    ? null
    : r'D:\test_goldens\_lab not found - generate it with test/tools/make_lab_goldens.py';

Uint8List _read(String name) => File('${_dir.path}\\$name').readAsBytesSync();

void main() {
  test('forward RGB->LAB: all 2^24 colours are identical to OpenCV', () {
    final ref = _read('lab_all.u8');
    expect(ref.length, (1 << 24) * 3);
    // process in slices so memory stays modest
    const slice = 1 << 20; // pixels
    var mismatches = 0;
    var maxDiff = 0;
    for (var start = 0; start < (1 << 24); start += slice) {
      final rgb = Uint8List(slice * 3);
      for (var k = 0; k < slice; k++) {
        final idx = start + k;
        rgb[k * 3] = (idx >> 16) & 255;
        rgb[k * 3 + 1] = (idx >> 8) & 255;
        rgb[k * 3 + 2] = idx & 255;
      }
      final lab = OpenCvLab.rgbToLab(rgb);
      for (var k = 0; k < slice * 3; k += 3) {
        var bad = false;
        for (var c = 0; c < 3; c++) {
          final d = (lab[k + c] - ref[start * 3 + k + c]).abs();
          if (d != 0) {
            bad = true;
            if (d > maxDiff) maxDiff = d;
          }
        }
        if (bad) mismatches++;
      }
    }
    // ignore: avoid_print
    print('RGB->LAB over all 16,777,216 colours: mismatching colours = $mismatches, max level difference = $maxDiff');
    expect(mismatches, 0);
  }, timeout: Timeout.none, skip: _skip);

  test('forward RGB->LAB: the structured set (ramps, near black, near white, random)', () {
    final rgb = _read('rgb_in.u8');
    final ref = _read('lab_ref.u8');
    final lab = OpenCvLab.rgbToLab(rgb);
    var mismatches = 0;
    for (var i = 0; i < lab.length; i++) {
      if (lab[i] != ref[i]) mismatches++;
    }
    // ignore: avoid_print
    print('RGB->LAB on ${rgb.length ~/ 3} structured colours: mismatching values = $mismatches');
    expect(mismatches, 0);
  }, skip: _skip);

  test('inverse LAB->RGB: close to OpenCV (not identical - see the class comment)', () {
    final lab = _read('lab_in.u8');
    final ref = _read('rgb_ref.u8');
    final rgb = OpenCvLab.labToRgb(lab);
    var different = 0;
    var maxDiff = 0;
    var sum = 0;
    for (var i = 0; i < rgb.length; i++) {
      final d = (rgb[i] - ref[i]).abs();
      if (d != 0) different++;
      if (d > maxDiff) maxDiff = d;
      sum += d;
    }
    final fraction = different / rgb.length;
    final meanAbs = sum / rgb.length / 255.0;
    // ignore: avoid_print
    print('LAB->RGB on ${lab.length ~/ 3} random Lab colours: different samples ${(fraction * 100).toStringAsFixed(2)}%, '
        'max level difference $maxDiff, mean abs difference ${meanAbs.toStringAsFixed(5)} (0-1 scale)');
    // Guard rails around the measured behaviour (about 8-9% of samples off by one level, a few by 2-3 for
    // out-of-gamut random colours); the real-image effect is tested in the golden preprocessing tests.
    expect(maxDiff, lessThanOrEqualTo(3));
    expect(meanAbs, lessThan(0.005));
  }, skip: _skip);
}
