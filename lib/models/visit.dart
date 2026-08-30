class Visit {
  final int? id;
  final int patientId;
  final String visitDate;
  final String eyeSide;
  final String? notes;

  Visit({
    this.id,
    required this.patientId,
    required this.visitDate,
    required this.eyeSide,
    this.notes,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'patient_id': patientId,
      'visit_date': visitDate,
      'eye_side': eyeSide,
      'notes': notes,
    };
  }

  factory Visit.fromMap(Map<String, dynamic> map) {
    return Visit(
      id: map['id'] as int?,
      patientId: map['patient_id'] as int,
      visitDate: map['visit_date'] as String,
      eyeSide: map['eye_side'] as String,
      notes: map['notes'] as String?,
    );
  }
}
