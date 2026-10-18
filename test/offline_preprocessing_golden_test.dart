// Golden tests for the offline preprocessing: every stage of DrPreprocessor is
// compared with the trainer's pipeline ("Pipeline A", run in Python/OpenCV).
//
// The goldens live OUTSIDE the repo in D:\test_goldens (they are derived from
// dataset images and must never be committed). When that folder is missing the
// tests are skipped with a clear message.
//
// Each stage is also tested ON ITS OWN, fed with the previous stage's golden
// output, so a failure points at the stage that is responsible instead of at
// the accumulated error of the whole chain.
//
//   flutter test test/offline_preprocessing_golden_test.dart
//   flutter test --exclude-tags golden        (skip them)
@Tags(['golden'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/services/dr_preprocessing.dart';

// ---------------------------------------------------------------------------
// TARGETS - written before the port (see docs/offline_preprocessing_notes.md).
// Tensor level, per image vs Pipeline A, 224x224x3 on the 0-1 scale:
// ---------------------------------------------------------------------------
const int cropBoxTolerancePx = 1; // identical, or within 1 px on every side
const double meanAbsDiffTarget = 0.01;
const double p999AbsDiffTarget = 0.07;
// also reported (no pass/fail): the raw max and the fraction of pixels above:
const double fractionThreshold = 0.05;
// Pure rescaling (uint8 -> float32 / 255) must match to float rounding:
const double scalingTolerance = 1e-6;

const String goldenRoot = r'D:\test_goldens';

final Directory _root = Directory(goldenRoot);
final String? _skipReason = _root.existsSync()
    ? null
    : '$goldenRoot not found - generate the goldens with the Python script described in '
        'docs/offline_preprocessing_notes.md (they are derived from dataset images and are not in the repo)';

// ---------------------------------------------------------------------------

class Golden {
  Golden(this.dir, this.meta);
  final Directory dir;
  final Map<String, dynamic> meta;

  String get name => meta['case'] as String;
  bool get isJpeg => meta['kind'] == 'jpg';
  String get sourcePath => meta['source'] as String;

  CropBox get box {
    final b = (meta['crop_box_xywh'] as List).cast<int>();
    return CropBox(b[0], b[1], b[2], b[3]);
  }

  Uint8List bytes(String key) => File('${dir.path}\\${(meta['files'] as Map)[key]}').readAsBytesSync();

  RgbImage rgb(String key, int w, int h) => RgbImage(w, h, bytes(key));

  RgbImage get croppedGolden {
    final s = (meta['crop_shape_hwc'] as List).cast<int>();
    return rgb('crop', s[1], s[0]);
  }

  RgbImage get resizedGolden => rgb('resize', 224, 224);
  RgbImage get claheGolden => rgb('clahe', 224, 224);

  Float32List get tensorGolden {
    final b = bytes('tensor');
    return Float32List.view(b.buffer, b.offsetInBytes, b.lengthInBytes ~/ 4);
  }

  Uint8List get sourceBytes => File(sourcePath).readAsBytesSync();
}

List<Golden> loadGoldens() {
  if (!_root.existsSync()) return const [];
  final dirs = _root.listSync().whereType<Directory>().toList()..sort((a, b) => a.path.compareTo(b.path));
  return [
    for (final d in dirs)
      if (File('${d.path}\\meta.json').existsSync())
        Golden(d, jsonDecode(File('${d.path}\\meta.json').readAsStringSync()) as Map<String, dynamic>),
  ];
}

class Diff {
  Diff(this.mean, this.p999, this.max, this.fracAbove);
  final double mean, p999, max, fracAbove;

  /// |a-b| of two equally long uint8 buffers, on the 0-1 scale.
  factory Diff.u8(Uint8List a, Uint8List b) {
    final d = Float64List(a.length);
    for (var i = 0; i < a.length; i++) {
      d[i] = (a[i] - b[i]).abs() / 255.0;
    }
    return Diff._from(d);
  }

  /// |a-b| of two equally long float buffers.
  factory Diff.f32(Float32List a, Float32List b) {
    final d = Float64List(a.length);
    for (var i = 0; i < a.length; i++) {
      d[i] = (a[i] - b[i]).abs();
    }
    return Diff._from(d);
  }

  factory Diff._from(Float64List d) {
    var sum = 0.0, mx = 0.0;
    var above = 0;
    for (final v in d) {
      sum += v;
      if (v > mx) mx = v;
      if (v > fractionThreshold) above++;
    }
    final sorted = Float64List.fromList(d)..sort();
    final p999 = sorted[((sorted.length - 1) * 0.999).floor()];
    return Diff(sum / d.length, p999, mx, above / d.length);
  }

  bool get meetsTargets => mean <= meanAbsDiffTarget && p999 <= p999AbsDiffTarget;

  @override
  String toString() =>
      'mean=${mean.toStringAsFixed(4)} p99.9=${p999.toStringAsFixed(4)} max=${max.toStringAsFixed(4)} '
      'frac>0.05=${(fracAbove * 100).toStringAsFixed(2)}%';
}

/// Largest per-side difference between two boxes (left, top, right, bottom edges).
int boxSideDiff(CropBox a, CropBox b) {
  return [
    (a.x - b.x).abs(),
    (a.y - b.y).abs(),
    (a.right - b.right).abs(),
    (a.bottom - b.bottom).abs(),
  ].reduce((m, v) => v > m ? v : m);
}

final List<String> _report = [];

void main() {
  final goldens = loadGoldens();

  if (_skipReason != null || goldens.isEmpty) {
    test('offline preprocessing goldens', () {}, skip: _skipReason ?? '$goldenRoot has no golden cases');
    return;
  }

  tearDownAll(() {
    // ignore: avoid_print
    print('\n=========== golden comparison summary (Dart vs Pipeline A) ===========');
    for (final line in _report) {
      // ignore: avoid_print
      print(line);
    }
    // ignore: avoid_print
    print('targets: crop box within $cropBoxTolerancePx px per side; mean <= $meanAbsDiffTarget; '
        'p99.9 <= $p999AbsDiffTarget (0-1 scale)');
  });

  for (final g in goldens) {
    group(g.name, () {
      late RgbImage decoded;

      setUpAll(() {
        decoded = DrPreprocessor.decode(g.sourceBytes);
      });

      if (g.isJpeg) {
        // Diagnostic only (not one of the targets): how far the Dart JPEG decoder is from libjpeg.
        test('info: JPEG decoder difference (Dart image package vs libjpeg)', () {
          final golden = g.rgb('decoded', (g.meta['original_wh'] as List)[0] as int, (g.meta['original_wh'] as List)[1] as int);
          expect([decoded.width, decoded.height], [golden.width, golden.height]);
          final d = Diff.u8(decoded.data, golden.data);
          _report.add('${g.name.padRight(24)} decode(JPEG)      $d   [info]');
        });
      }

      test('crop box is within $cropBoxTolerancePx px of Pipeline A on every side', () {
        final box = DrPreprocessor.findCropBox(decoded);
        final side = boxSideDiff(box, g.box);
        _report.add('${g.name.padRight(24)} crop box          ours=$box golden=${g.box} worst side off by $side px');
        expect(side, lessThanOrEqualTo(cropBoxTolerancePx), reason: 'ours=$box golden=${g.box}');
      });

      test('crop stage: cutting the golden box out of the decoded image', () {
        if (decoded.width * decoded.height * 3 != (g.meta['original_wh'] as List).cast<int>().reduce((a, b) => a * b) * 3) {
          fail('decoded size differs from the golden original size');
        }
        final cropped = DrPreprocessor.crop(decoded, g.box);
        final golden = g.croppedGolden;
        expect([cropped.width, cropped.height], [golden.width, golden.height]);
        final d = Diff.u8(cropped.data, golden.data);
        _report.add('${g.name.padRight(24)} crop array        $d');
        // PNG is lossless: the cut-out must be identical. JPEG additionally carries the decoder difference.
        expect(d.mean, lessThanOrEqualTo(g.isJpeg ? meanAbsDiffTarget : 0.0), reason: '$d');
      });

      test('resize stage (input = golden crop) meets the targets', () {
        final out = DrPreprocessor.resize(g.croppedGolden);
        final d = Diff.u8(out.data, g.resizedGolden.data);
        _report.add('${g.name.padRight(24)} resize 224        $d');
        expect(d.mean, lessThanOrEqualTo(meanAbsDiffTarget), reason: 'mean: $d');
        expect(d.p999, lessThanOrEqualTo(p999AbsDiffTarget), reason: 'p99.9: $d');
      });

      test('contrast stage / CLAHE (input = golden resize) meets the targets', () {
        final out = DrPreprocessor.clahe(g.resizedGolden);
        final d = Diff.u8(out.data, g.claheGolden.data);
        _report.add('${g.name.padRight(24)} CLAHE (LAB)       $d');
        expect(d.mean, lessThanOrEqualTo(meanAbsDiffTarget), reason: 'mean: $d');
        expect(d.p999, lessThanOrEqualTo(p999AbsDiffTarget), reason: 'p99.9: $d');
      });

      test('scaling stage (input = golden CLAHE) matches the golden tensor', () {
        final t = DrPreprocessor.toTensor(g.claheGolden);
        final d = Diff.f32(t, g.tensorGolden);
        _report.add('${g.name.padRight(24)} scaling /255      max=${d.max.toStringAsExponential(2)}');
        expect(d.max, lessThanOrEqualTo(scalingTolerance), reason: '$d');
      });

      test('END TO END: final tensor vs Pipeline A meets the targets', () {
        final stages = DrPreprocessor.run(g.sourceBytes);
        final d = Diff.f32(stages.tensor, g.tensorGolden);
        _report.add('${g.name.padRight(24)} END-TO-END tensor $d');
        expect(d.mean, lessThanOrEqualTo(meanAbsDiffTarget), reason: 'mean: $d');
        expect(d.p999, lessThanOrEqualTo(p999AbsDiffTarget), reason: 'p99.9: $d');
      });
    });
  }
}
