class Diagnosis {
  final int? id;
  final int imageId;
  final String prediction;
  final double confidence;
  final String modelVersion;

  Diagnosis({
    this.id,
    required this.imageId,
    required this.prediction,
    required this.confidence,
    required this.modelVersion,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'image_id': imageId,
      'prediction': prediction,
      'confidence': confidence,
      'model_version': modelVersion,
    };
  }

  factory Diagnosis.fromMap(Map<String, dynamic> map) {
    return Diagnosis(
      id: map['id'] as int?,
      imageId: map['image_id'] as int,
      prediction: map['prediction'] as String,
      confidence: (map['confidence'] as num).toDouble(),
      modelVersion: map['model_version'] as String,
    );
  }
}
