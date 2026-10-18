import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import 'package:dr_screening_app/services/upload_copy_builder.dart';

int _crc32(List<int> data) {
  var c = 0xFFFFFFFF;
  for (final byte in data) {
    c ^= byte;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB88320 : c >> 1;
    }
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// A PNG that contains only a signature, IHDR (with the given size), an empty
/// IDAT and IEND. Its header is valid but it can NOT be decoded into pixels, so
/// if a size check ever decoded it first, the result would be "unreadable"
/// instead of "photo too large".
Uint8List headerOnlyPng(int width, int height) {
  final b = BytesBuilder();
  void chunk(String type, List<int> data) {
    b.add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List());
    b.add(type.codeUnits);
    b.add(data);
    // the reader verifies the IHDR checksum, so compute a real CRC-32
    b.add((ByteData(4)..setUint32(0, _crc32([...type.codeUnits, ...data]))).buffer.asUint8List());
  }

  b.add([137, 80, 78, 71, 13, 10, 26, 10]);
  final ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2); // RGB
  chunk('IHDR', ihdr.buffer.asUint8List());
  chunk('IDAT', const []);
  chunk('IEND', const []);
  return b.toBytes();
}

/// A JPEG with SOI, SOF0 (the given size), SOS and EOI but no real scan data.
Uint8List headerOnlyJpeg(int width, int height) {
  final sof = ByteData(17)
    ..setUint16(0, 17) // segment length
    ..setUint8(2, 8) // precision
    ..setUint16(3, height)
    ..setUint16(5, width)
    ..setUint8(7, 3); // components
  for (var i = 0; i < 3; i++) {
    sof
      ..setUint8(8 + i * 3, i + 1)
      ..setUint8(9 + i * 3, 0x11)
      ..setUint8(10 + i * 3, 0);
  }
  final sos = ByteData(12)
    ..setUint16(0, 12)
    ..setUint8(2, 3);
  for (var i = 0; i < 3; i++) {
    sos
      ..setUint8(3 + i * 2, i + 1)
      ..setUint8(4 + i * 2, 0);
  }
  return Uint8List.fromList([
    0xFF, 0xD8,
    0xFF, 0xC0, ...sof.buffer.asUint8List(),
    0xFF, 0xDA, ...sos.buffer.asUint8List(),
    0xFF, 0xD9,
  ]);
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dr_upload_copy_test');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  String writeFile(String name, List<int> bytes) {
    final path = p.join(dir.path, name);
    File(path).writeAsBytesSync(bytes);
    return path;
  }

  String writePng(String name, int w, int h) {
    final image = img.Image(width: w, height: h);
    // some non-flat content so the encoder does real work
    for (var y = 0; y < h; y += 7) {
      for (var x = 0; x < w; x++) {
        image.setPixelRgb(x, y, (x * 255) ~/ w, (y * 255) ~/ h, 90);
      }
    }
    return writeFile(name, img.encodePng(image));
  }

  img.Image decodeJpegCopy(UploadCopyResult r) {
    expect(r.status, UploadCopyStatus.ok);
    final out = img.decodeJpg(r.jpegBytes!);
    expect(out, isNotNull);
    return out!;
  }

  test('landscape photo is downscaled to long side 2048 and the original is untouched', () {
    final path = writePng('land.png', 4000, 3000);
    final before = File(path).readAsBytesSync();
    final r = UploadCopyBuilder.buildSync(path);
    final out = decodeJpegCopy(r);
    expect([out.width, out.height], [2048, 1536]);
    expect([r.sourceWidth, r.sourceHeight], [4000, 3000]);
    expect(File(path).readAsBytesSync(), before);
    // JPEG signature
    expect(r.jpegBytes!.sublist(0, 2), [0xFF, 0xD8]);
  });

  test('portrait photo is downscaled so the long side is 2048', () {
    final r = UploadCopyBuilder.buildSync(writePng('port.png', 3000, 4000));
    final out = decodeJpegCopy(r);
    expect([out.width, out.height], [1536, 2048]);
  });

  test('a small photo is never upscaled', () {
    final r = UploadCopyBuilder.buildSync(writePng('small.png', 800, 600));
    final out = decodeJpegCopy(r);
    expect([out.width, out.height], [800, 600]);
  });

  test('EXIF rotation is baked in before the upload', () {
    final image = img.Image(width: 600, height: 400);
    for (var x = 0; x < 600; x++) {
      for (var y = 0; y < 400; y++) {
        image.setPixelRgb(x, y, x % 256, y % 256, 50);
      }
    }
    image.exif.imageIfd.orientation = 6; // 6 = rotate 90 degrees clockwise to display

    // Exercises the copy step with an image that carries the orientation tag.
    // (Parsing the tag out of a real phone JPEG *file* is the image package's
    // job and is not covered here - check it with a real phone photo.)
    final copy = img.decodeJpg(UploadCopyBuilder.encodeCopy(image))!;
    expect([copy.width, copy.height], [400, 600], reason: 'rotation applied: 600x400 displays as 400x600');
    expect(copy.exif.imageIfd.hasOrientation && copy.exif.imageIfd.orientation != 1, isFalse,
        reason: 'no stale orientation tag left on the copy');

    // and a downscale case: rotated first, then the LONG side (now vertical) is 2048
    final big = img.Image(width: 4000, height: 3000)..exif.imageIfd.orientation = 6;
    final bigCopy = img.decodeJpg(UploadCopyBuilder.encodeCopy(big))!;
    expect([bigCopy.width, bigCopy.height], [1536, 2048]);
  });

  test('the upload copy carries no EXIF at all (camera details, timestamps, GPS)', () {
    final image = img.Image(width: 600, height: 400);
    for (var x = 0; x < 600; x++) {
      for (var y = 0; y < 400; y++) {
        image.setPixelRgb(x, y, x % 256, y % 256, 50);
      }
    }
    image.exif.imageIfd['Make'] = 'SECRET-PHONE-MAKER';
    image.exif.imageIfd['Model'] = 'SECRET-MODEL';
    image.exif.imageIfd['DateTime'] = '2026:10:18 10:00:00';
    image.exif.gpsIfd['GPSLatitudeRef'] = 'N';
    image.exif.imageIfd.orientation = 6;

    // the source really does carry the details (so this test cannot pass by accident)
    final source = String.fromCharCodes(img.encodeJpg(image));
    expect(source, contains('SECRET-PHONE-MAKER'));

    final bytes = UploadCopyBuilder.encodeCopy(image);
    final text = String.fromCharCodes(bytes);
    expect(text, isNot(contains('SECRET')));
    expect(text, isNot(contains('Exif')), reason: 'no EXIF segment in the copy at all');
    final copy = img.decodeJpg(bytes)!;
    expect(copy.exif.isEmpty, isTrue);
    expect([copy.width, copy.height], [400, 600], reason: 'the rotation was still baked into the pixels');

    // the caller's image is left as it was
    expect(image.exif.imageIfd['Make']?.toString(), 'SECRET-PHONE-MAKER');
  });

  test('over 25 MP is refused from the header alone (a decode would have failed instead)', () {
    final png = writeFile('huge.png', headerOnlyPng(6000, 5000)); // 30 MP
    final r = UploadCopyBuilder.buildSync(png);
    expect(r.status, UploadCopyStatus.photoTooLarge);
    expect([r.sourceWidth, r.sourceHeight], [6000, 5000]);
    expect(r.jpegBytes, isNull);

    final jpg = writeFile('huge.jpg', headerOnlyJpeg(7000, 5000)); // 35 MP
    final rj = UploadCopyBuilder.buildSync(jpg);
    expect(rj.status, UploadCopyStatus.photoTooLarge);
    expect([rj.sourceWidth, rj.sourceHeight], [7000, 5000]);
  });

  test('the 25 MP boundary: 25,000,001 px is refused, 25,000,000 px passes the guard', () {
    // 5000 x 5001 = 25,005,000 > 25,000,000 -> refused by the guard
    final over = UploadCopyBuilder.buildSync(writeFile('over.png', headerOnlyPng(5000, 5001)));
    expect(over.status, UploadCopyStatus.photoTooLarge);
    // 5000 x 5000 = exactly 25,000,000 -> not refused; this fake has no pixel data,
    // so the (attempted) decode fails and the result is "unreadable", NOT "too large".
    final at = UploadCopyBuilder.buildSync(writeFile('at.png', headerOnlyPng(5000, 5000)));
    expect(at.status, UploadCopyStatus.unreadable);
  });

  test('missing file and non-image bytes are "unreadable", not a crash', () {
    expect(UploadCopyBuilder.buildSync(p.join(dir.path, 'nope.jpg')).status, UploadCopyStatus.unreadable);
    final junk = writeFile('junk.jpg', List<int>.generate(500, (i) => i % 251));
    expect(UploadCopyBuilder.buildSync(junk).status, UploadCopyStatus.unreadable);
    expect(UploadCopyBuilder.buildSync(writeFile('empty.jpg', const [])).status, UploadCopyStatus.unreadable);
  });

  test('build() runs the same work on a background isolate', () async {
    final path = writePng('iso.png', 3000, 2000);
    final r = await UploadCopyBuilder.build(path);
    final out = decodeJpegCopy(r);
    expect([out.width, out.height], [2048, 1365]);
  });
}
