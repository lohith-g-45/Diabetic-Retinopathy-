// Behaviour tests for DrPreprocessor that need no external data (synthetic images only).
// The comparison with the trainer's pipeline is in offline_preprocessing_golden_test.dart.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'package:dr_screening_app/services/dr_preprocessing.dart';

/// A fundus-like synthetic photo: black background, a reddish disc with some
/// structure, and a few isolated bright specks in the border.
img.Image syntheticPhoto(int w, int h, {bool specks = true}) {
  final image = img.Image(width: w, height: h);
  final cx = w * 0.55, cy = h * 0.5, radius = math.min(w, h) * 0.42;
  final rng = math.Random(7);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final d = math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy));
      if (d < radius) {
        final shade = 1.0 - d / radius * 0.6;
        final vein = (math.sin(x * 0.07) * math.cos(y * 0.05) + 1) * 12;
        image.setPixelRgb(
          x,
          y,
          (190 * shade + vein).round().clamp(0, 255),
          (80 * shade + vein / 2).round().clamp(0, 255),
          (40 * shade).round().clamp(0, 255),
        );
      }
    }
  }
  if (specks) {
    for (var i = 0; i < 6; i++) {
      image.setPixelRgb(rng.nextInt(w ~/ 6), rng.nextInt(h), 60, 60, 60); // left-edge specks
    }
  }
  return image;
}

RgbImage toRgb(img.Image image) {
  final out = Uint8List(image.width * image.height * 3);
  var o = 0;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final px = image.getPixel(x, y);
      out[o++] = px.r.toInt();
      out[o++] = px.g.toInt();
      out[o++] = px.b.toInt();
    }
  }
  return RgbImage(image.width, image.height, out);
}

/// Brute-force definition: bounding rectangle of every pixel with gray > 10,
/// gray = (R*9798 + G*19235 + B*3735 + 16384) >> 15 (OpenCV's 8-bit RGB2GRAY).
CropBox bruteForceBox(RgbImage im) {
  var minX = im.width, minY = im.height, maxX = -1, maxY = -1;
  for (var y = 0; y < im.height; y++) {
    for (var x = 0; x < im.width; x++) {
      final i = (y * im.width + x) * im.channels;
      final gray = (im.data[i] * 9798 + im.data[i + 1] * 19235 + im.data[i + 2] * 3735 + 16384) >> 15;
      if (gray > 10) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < 0) return CropBox(0, 0, im.width, im.height);
  return CropBox(minX, minY, maxX - minX + 1, maxY - minY + 1);
}

void main() {
  group('crop box scan', () {
    test('equals a brute-force scan of every pixel (random sparse images, specks, edges)', () {
      final rng = math.Random(42);
      for (var trial = 0; trial < 300; trial++) {
        final w = 1 + rng.nextInt(60), h = 1 + rng.nextInt(60);
        final data = Uint8List(w * h * 3);
        final density = [0.0, 0.002, 0.01, 0.1, 0.6][trial % 5];
        for (var i = 0; i < w * h; i++) {
          if (rng.nextDouble() < density) {
            // brightness around the threshold so some pixels count and some do not
            final v = rng.nextInt(40);
            data[i * 3] = v;
            data[i * 3 + 1] = rng.nextInt(40);
            data[i * 3 + 2] = rng.nextInt(60);
          }
        }
        final im = RgbImage(w, h, data);
        expect(DrPreprocessor.findCropBox(im), bruteForceBox(im), reason: 'trial $trial (${w}x$h, density $density)');
      }
    });

    test('works on 4-channel (RGBA) pixels and ignores alpha', () {
      final rng = math.Random(3);
      final w = 40, h = 30;
      final data = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        data[i * 4 + 3] = 255; // opaque alpha must not count as content
      }
      data[(12 * w + 7) * 4] = 200;
      data[(20 * w + 33) * 4 + 1] = 200;
      final im = RgbImage(w, h, data, channels: 4);
      expect(DrPreprocessor.findCropBox(im), bruteForceBox(im));
      expect(rng.nextInt(2), isNonNegative); // keeps the import used
    });

    test('an all-black image falls back to the whole image', () {
      final im = RgbImage(50, 40, Uint8List(50 * 40 * 3));
      expect(DrPreprocessor.findCropBox(im), CropBox(0, 0, 50, 40));
    });

    test('a pixel exactly at the threshold (gray 10) does not count, gray 11 does', () {
      // gray of (g only) = g * 19235 / 32768 -> 17 gives 9.98 -> 10 (not counted), 18 gives 10.57 -> 11 (counted)
      final data = Uint8List(10 * 10 * 3);
      data[(4 * 10 + 5) * 3 + 1] = 17;
      expect(DrPreprocessor.findCropBox(RgbImage(10, 10, data)), CropBox(0, 0, 10, 10), reason: 'nothing above 10 -> fallback');
      data[(4 * 10 + 5) * 3 + 1] = 18;
      expect(DrPreprocessor.findCropBox(RgbImage(10, 10, data)), CropBox(5, 4, 1, 1));
    });
  });

  group('resize', () {
    test('a 224x224 image comes back unchanged (as in OpenCV)', () {
      final rng = math.Random(1);
      final data = Uint8List(224 * 224 * 3)..setAll(0, List<int>.generate(224 * 224 * 3, (_) => rng.nextInt(256)));
      final out = DrPreprocessor.resize(RgbImage(224, 224, data));
      expect(out.data, data);
    });

    test('resizing a region equals cropping then resizing', () {
      final im = toRgb(syntheticPhoto(500, 400));
      final box = CropBox(40, 30, 333, 301);
      expect(DrPreprocessor.resizeRegion(im, box).data, DrPreprocessor.resize(DrPreprocessor.crop(im, box)).data);
    });
  });

  group('whole pipeline', () {
    test('the app path (no intermediate copies) gives the same tensor as the step-by-step path', () {
      final bytes = Uint8List.fromList(img.encodePng(syntheticPhoto(640, 480)));
      final steps = DrPreprocessor.run(bytes);
      final app = DrPreprocessor.preprocessBytes(bytes);
      expect(app.box, steps.box);
      expect(app.tensor.length, 224 * 224 * 3);
      expect(app.tensor, steps.tensor);
      expect(app.tensor.every((v) => v >= 0.0 && v <= 1.0), isTrue);
    });

    test('RGBA and greyscale files are decoded and processed', () {
      final rgba = img.Image(width: 120, height: 100, numChannels: 4);
      for (var y = 0; y < 100; y++) {
        for (var x = 0; x < 120; x++) {
          rgba.setPixelRgba(x, y, 10 + x, 30 + y, 90, 255);
        }
      }
      final d4 = DrPreprocessor.decode(Uint8List.fromList(img.encodePng(rgba)));
      expect(d4.channels, 4);
      expect(DrPreprocessor.preprocessDecoded(d4).tensor.length, 224 * 224 * 3);

      final gray = img.Image(width: 90, height: 70, numChannels: 1);
      for (var y = 0; y < 70; y++) {
        for (var x = 0; x < 90; x++) {
          gray.setPixelRgb(x, y, x * 2, x * 2, x * 2);
        }
      }
      final d1 = DrPreprocessor.decode(Uint8List.fromList(img.encodePng(gray)));
      expect(d1.channels, 3);
      expect(DrPreprocessor.preprocessDecoded(d1).tensor.length, 224 * 224 * 3);
    });

    test('an all-black photo still produces a tensor (no crash)', () {
      final black = img.Image(width: 80, height: 60);
      final r = DrPreprocessor.preprocessBytes(Uint8List.fromList(img.encodePng(black)));
      expect(r.box, CropBox(0, 0, 80, 60));
      expect(r.tensor.length, 224 * 224 * 3);
    });
  });

  group('EXIF orientation', () {
    // Applying the rotation to the small 224x224 result must equal OpenCV's way
    // (rotate the full image first, then crop and resize).
    for (var orientation = 2; orientation <= 8; orientation++) {
      test('orientation $orientation: rotate-after-resize equals rotate-first', () {
        final photo = syntheticPhoto(430, 310);
        final rotatedFirst = photo.clone()..exif.imageIfd.orientation = orientation;
        final full = toRgb(img.bakeOrientation(rotatedFirst));
        final reference = DrPreprocessor.preprocessDecoded(full).tensor;

        final unrotated = toRgb(photo);
        final tagged = RgbImage(unrotated.width, unrotated.height, unrotated.data, exifOrientation: orientation);
        final ours = DrPreprocessor.preprocessDecoded(tagged).tensor;

        var maxDiff = 0.0, sum = 0.0;
        for (var i = 0; i < ours.length; i++) {
          final d = (ours[i] - reference[i]).abs();
          sum += d;
          if (d > maxDiff) maxDiff = d;
        }
        expect(sum / ours.length, lessThan(0.002), reason: 'mean difference');
        expect(maxDiff, lessThan(0.05), reason: 'max difference');
      });
    }
  });

  group('preprocessFile (background isolate)', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('dr_preproc_test'));
    tearDown(() async => tmp.delete(recursive: true));

    test('gives the same result as processing the bytes directly', () async {
      final bytes = Uint8List.fromList(img.encodePng(syntheticPhoto(300, 260)));
      final path = p.join(tmp.path, 'a.png');
      File(path).writeAsBytesSync(bytes);
      final viaIsolate = await DrPreprocessor.preprocessFile(path);
      final direct = DrPreprocessor.preprocessBytes(bytes);
      expect(viaIsolate.tensor, direct.tensor);
      expect(viaIsolate.box, direct.box);
    });

    test('a file that is not an image throws FormatException; a missing file throws FileSystemException', () async {
      final junk = p.join(tmp.path, 'junk.png');
      File(junk).writeAsBytesSync(List<int>.generate(300, (i) => i % 200));
      await expectLater(DrPreprocessor.preprocessFile(junk), throwsA(isA<FormatException>()));
      await expectLater(DrPreprocessor.preprocessFile(p.join(tmp.path, 'nope.png')), throwsA(isA<FileSystemException>()));
    });
  });
}
