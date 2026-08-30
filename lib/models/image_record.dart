class ImageRecord {
  final int? id;
  final int visitId;
  final String localFilePath;
  final String source;
  final String timestamp;

  ImageRecord({
    this.id,
    required this.visitId,
    required this.localFilePath,
    required this.source,
    required this.timestamp,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'visit_id': visitId,
      'local_file_path': localFilePath,
      'source': source,
      'timestamp': timestamp,
    };
  }

  factory ImageRecord.fromMap(Map<String, dynamic> map) {
    return ImageRecord(
      id: map['id'] as int?,
      visitId: map['visit_id'] as int,
      localFilePath: map['local_file_path'] as String,
      source: map['source'] as String,
      timestamp: map['timestamp'] as String,
    );
  }
}
