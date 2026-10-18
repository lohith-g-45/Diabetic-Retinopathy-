import 'dart:convert';

class Diagnosis {
  final int? id;
  final int imageId;
  final String prediction;
  final double confidence;
  final String modelVersion;

  // Online (server, 5-class) result. All null until online grading has
  // succeeded for this image.
  final String? detailedGrade;
  final Map<String, double>? classProbabilities;
  final String? onlineModelVersion;

  Diagnosis({
    this.id,
    required this.imageId,
    required this.prediction,
    required this.confidence,
    required this.modelVersion,
    this.detailedGrade,
    this.classProbabilities,
    this.onlineModelVersion,
  });

  bool get hasOnlineGrade => detailedGrade != null && classProbabilities != null;

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'image_id': imageId,
      'prediction': prediction,
      'confidence': confidence,
      'model_version': modelVersion,
      'detailed_grade': detailedGrade,
      'class_probabilities': classProbabilities == null ? null : jsonEncode(classProbabilities),
      'online_model_version': onlineModelVersion,
    };
  }

  factory Diagnosis.fromMap(Map<String, dynamic> map) {
    return Diagnosis(
      id: map['id'] as int?,
      imageId: map['image_id'] as int,
      prediction: map['prediction'] as String,
      confidence: (map['confidence'] as num).toDouble(),
      modelVersion: map['model_version'] as String,
      detailedGrade: map['detailed_grade'] as String?,
      classProbabilities: _decodeProbabilities(map['class_probabilities']),
      onlineModelVersion: map['online_model_version'] as String?,
    );
  }

  static Map<String, double>? _decodeProbabilities(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return decoded.map((k, v) => MapEntry(k as String, (v as num).toDouble()));
    } catch (_) {
      return null; // a damaged value must never break the offline result
    }
  }
}
