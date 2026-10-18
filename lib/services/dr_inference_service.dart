import 'package:tflite_flutter/tflite_flutter.dart';

import 'dr_preprocessing.dart';

class DrPrediction {
  DrPrediction({required this.label, required this.confidence});

  final String label; // 'No DR' or 'Referable DR'
  // Confidence in the PREDICTED label (0.0-1.0), not the raw model output.
  // The model's raw sigmoid output is always P(Referable DR) — for a "No DR"
  // prediction that raw value is <0.5, so displaying it unconverted would
  // show a low percentage for a confident "No DR" call. This is P(label).
  final double confidence;
}

/// Runs the on-device MobileNetV2 DR classifier. The image preprocessing
/// (crop the black fundus border -> resize to 224x224 -> CLAHE contrast
/// enhancement -> 0-1 scaling) lives in [DrPreprocessor], where each stage can
/// be tested against the trainer's pipeline.
class DrInferenceService {
  DrInferenceService._internal();
  static final DrInferenceService instance = DrInferenceService._internal();

  static const String modelVersion = 'mobilenetv2-aptos-v1';
  static const String modelAsset = 'assets/models/dr_model.tflite';
  static const int inputSize = DrPreprocessor.inputSize;
  static const double threshold = 0.5;

  Interpreter? _interpreter;

  Future<Interpreter> _getInterpreter() async {
    return _interpreter ??= await Interpreter.fromAsset(modelAsset);
  }

  Future<DrPrediction> predict(String imagePath) async {
    final PreprocessResult preprocessed;
    try {
      // Decode + crop + resize + contrast run on a background isolate.
      preprocessed = await DrPreprocessor.preprocessFile(imagePath);
    } on FormatException {
      throw Exception('Could not decode image at $imagePath');
    }

    final input = _toInputTensor(preprocessed.tensor);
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

  /// [1, 224, 224, 3] nested lists, as the interpreter expects.
  List<List<List<List<double>>>> _toInputTensor(List<double> flat) {
    return [
      List.generate(inputSize, (y) {
        return List.generate(inputSize, (x) {
          final i = (y * inputSize + x) * 3;
          return [flat[i], flat[i + 1], flat[i + 2]];
        });
      }),
    ];
  }
}
