// On-device check of the offline preprocessing (run it with --no-uninstall; the app's data is kept).
//
// One file, three modes, selected with --dart-define so no image id or path is stored in the repo:
//   MODE=parity           SET=<name> DIR=<device dir> EXT=<png|jpg> IDS=<id,id,...>
//        preprocess every <DIR>/<id>.<EXT> with the app's own path (background isolate, pure-Dart decoder),
//        run the on-device model, print one line per image:  PARITY,<set>,<id>,<P(referable DR)>,<pre ms>,<model ms>
//   MODE=parity_platform  same, but the JPEG is decoded by Flutter's platform codec (dart:ui) instead
//   MODE=large            FILES=<path,path,...>  time + result for big photos, one at a time, then wait so that
//                         `adb shell dumpsys meminfo` can be taken from the PC (marker lines LARGE_DONE,<name>)
//
//   flutter test integration_test/offline_preprocessing_device_test.dart -d <device> --no-uninstall --dart-define=MODE=parity ...
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import 'package:dr_screening_app/services/dr_inference_service.dart';
import 'package:dr_screening_app/services/dr_preprocessing.dart';

const _mode = String.fromEnvironment('MODE', defaultValue: 'parity');
const _set = String.fromEnvironment('SET');
const _dir = String.fromEnvironment('DIR');
const _ext = String.fromEnvironment('EXT', defaultValue: 'png');
const _ids = String.fromEnvironment('IDS');
const _files = String.fromEnvironment('FILES');
const _holdSeconds = int.fromEnvironment('HOLD_SECONDS', defaultValue: 20);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('offline preprocessing on the device ($_mode)', (tester) async {
    final interpreter = await Interpreter.fromAsset(DrInferenceService.modelAsset);

    double probability(Float32List tensor) {
      const n = DrPreprocessor.inputSize;
      final input = [
        List.generate(n, (y) => List.generate(n, (x) {
              final i = (y * n + x) * 3;
              return [tensor[i], tensor[i + 1], tensor[i + 2]];
            })),
      ];
      final output = [List.filled(1, 0.0)];
      interpreter.run(input, output);
      return output[0][0];
    }

    if (_mode == 'large') {
      for (final path in _files.split(',').where((s) => s.isNotEmpty)) {
        final name = path.split('/').last;
        // ignore: avoid_print
        print('LARGE_START,$name,bytes=${File(path).lengthSync()}');
        final sw = Stopwatch()..start();
        try {
          final r = await DrPreprocessor.preprocessFile(path);
          final preMs = sw.elapsedMilliseconds;
          sw.reset();
          final p = probability(r.tensor);
          final infMs = sw.elapsedMilliseconds;
          if (name.startsWith('camera')) {
            // the tensor as 0-255 bytes, for a pixel-for-pixel comparison with OpenCV on the PC
            final bytes = Uint8List(r.tensor.length);
            for (var i = 0; i < bytes.length; i++) {
              bytes[i] = (r.tensor[i] * 255.0).round();
            }
            File('${Directory.systemTemp.path}/camera_tensor.u8').writeAsBytesSync(bytes);
          }
          // ignore: avoid_print
          print('LARGE_RESULT,$name,size=${r.sourceWidth}x${r.sourceHeight},exif=${r.exifOrientation},'
              'box=${r.box.x}:${r.box.y}:${r.box.width}:${r.box.height},pre_ms=$preMs,model_ms=$infMs,P=${p.toStringAsFixed(4)}');
        } catch (e) {
          // ignore: avoid_print
          print('LARGE_ERROR,$name,${e.runtimeType},$e');
        }
        // ignore: avoid_print
        print('LARGE_DONE,$name');
        await Future<void>.delayed(const Duration(seconds: _holdSeconds)); // time to read meminfo from the PC
      }
      return;
    }

    final ids = _ids.split(',').where((s) => s.isNotEmpty).toList();
    expect(ids, isNotEmpty, reason: 'pass --dart-define=IDS=id1,id2,...');
    for (final id in ids) {
      final path = '$_dir/$id.$_ext';
      final sw = Stopwatch()..start();
      final PreprocessResult r;
      if (_mode == 'parity_platform') {
        final codec = await ui.instantiateImageCodec(File(path).readAsBytesSync());
        final frame = await codec.getNextFrame();
        final rgba = (await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
        r = DrPreprocessor.preprocessDecoded(RgbImage(frame.image.width, frame.image.height, rgba, channels: 4));
      } else {
        r = await DrPreprocessor.preprocessFile(path);
      }
      final preMs = sw.elapsedMilliseconds;
      sw.reset();
      final p = probability(r.tensor);
      // ignore: avoid_print
      print('PARITY,$_set,$id,$p,$preMs,${sw.elapsedMilliseconds}');
    }
    // ignore: avoid_print
    print('PARITY_DONE,$_set,${ids.length}');
  }, timeout: Timeout.none);
}
