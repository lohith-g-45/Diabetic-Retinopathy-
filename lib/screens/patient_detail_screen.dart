import 'dart:io';

import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/diagnosis.dart';
import '../models/image_record.dart';
import '../models/patient.dart';
import '../models/visit.dart';
import '../utils/date_format.dart';
import 'add_patient_screen.dart';
import 'image_capture_screen.dart';
import 'visit_detail_screen.dart';

typedef _VisitExtras = ({List<ImageRecord> images, Diagnosis? diagnosis});

class PatientDetailScreen extends StatefulWidget {
  const PatientDetailScreen({super.key, required this.patient});

  final Patient patient;

  @override
  State<PatientDetailScreen> createState() => _PatientDetailScreenState();
}

class _PatientDetailScreenState extends State<PatientDetailScreen> {
  late Patient _patient = widget.patient;
  late Future<List<Visit>> _visitsFuture;
  bool _isDeleting = false;

  @override
  void initState() {
    super.initState();
    _loadVisits();
  }

  void _loadVisits() {
    _visitsFuture = DatabaseHelper.instance.getVisitsForPatient(_patient.id!);
  }

  Future<void> _editPatient() async {
    final updated = await Navigator.of(context).push<Patient>(
      MaterialPageRoute(builder: (_) => AddPatientScreen(existingPatient: _patient)),
    );
    if (updated == null) return;
    if (!mounted) return;
    setState(() => _patient = updated);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Patient updated')),
    );
  }

  Future<void> _confirmDeletePatient() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete patient?'),
        content: Text(
          'This permanently removes ${_patient.name} and every visit, image, '
          'and diagnosis on record for them. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    setState(() => _isDeleting = true);
    await DatabaseHelper.instance.deletePatient(_patient.id!);

    if (!mounted) return;
    Navigator.of(context).pop('deleted');
  }

  Future<_VisitExtras> _loadVisitExtras(int visitId) async {
    final images = await DatabaseHelper.instance.getImagesForVisit(visitId);
    Diagnosis? diagnosis;
    if (images.isNotEmpty && images.first.id != null) {
      diagnosis = await DatabaseHelper.instance.getDiagnosisForImage(images.first.id!);
    }
    return (images: images, diagnosis: diagnosis);
  }

  @override
  Widget build(BuildContext context) {
    final patient = _patient;

    return Scaffold(
      appBar: AppBar(
        title: Text(patient.name),
        actions: [
          if (_isDeleting)
            const Padding(
              padding: EdgeInsets.all(16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            PopupMenuButton<String>(
              onSelected: (value) {
                if (value == 'edit') _editPatient();
                if (value == 'delete') _confirmDeletePatient();
              },
              itemBuilder: (context) => const [
                PopupMenuItem(value: 'edit', child: Text('Edit Patient')),
                PopupMenuItem(value: 'delete', child: Text('Delete Patient')),
              ],
            ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(patient.name, style: Theme.of(context).textTheme.titleLarge),
                    const SizedBox(height: 8),
                    Text('Age: ${patient.age}  •  Gender: ${patient.gender}'),
                    const SizedBox(height: 4),
                    Text('Phone: ${patient.phone}'),
                  ],
                ),
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('Visit History', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: FutureBuilder<List<Visit>>(
              future: _visitsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                final visits = snapshot.data ?? [];
                if (visits.isEmpty) {
                  return const Center(child: Text('No visits recorded yet.'));
                }
                return ListView.builder(
                  itemCount: visits.length,
                  itemBuilder: (context, index) {
                    final visit = visits[index];
                    return FutureBuilder<_VisitExtras>(
                      future: _loadVisitExtras(visit.id!),
                      builder: (context, extrasSnapshot) {
                        final images = extrasSnapshot.data?.images ?? const <ImageRecord>[];
                        final diagnosis = extrasSnapshot.data?.diagnosis;

                        final subtitleLines = <String>[
                          if (visit.notes != null && visit.notes!.isNotEmpty) visit.notes!,
                          if (diagnosis != null)
                            '${diagnosis.prediction} (${(diagnosis.confidence * 100).toStringAsFixed(0)}%)',
                        ];

                        return Card(
                          child: ListTile(
                            onTap: () async {
                              final result = await Navigator.of(context).push<String>(
                                MaterialPageRoute(
                                  builder: (_) => VisitDetailScreen(visit: visit),
                                ),
                              );
                              if (result != 'deleted') return;
                              if (!context.mounted) return;
                              setState(_loadVisits);
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(content: Text('Visit deleted')),
                              );
                            },
                            leading: images.isEmpty
                                ? const CircleAvatar(child: Icon(Icons.event_note))
                                : ClipRRect(
                                    borderRadius: BorderRadius.circular(4),
                                    child: Image.file(
                                      File(images.first.localFilePath),
                                      width: 48,
                                      height: 48,
                                      fit: BoxFit.cover,
                                      errorBuilder: (context, error, stackTrace) =>
                                          const Icon(Icons.broken_image),
                                    ),
                                  ),
                            title: Text(
                              '${formatDisplayDate(visit.visitDate)} — Eye: ${visit.eyeSide}',
                            ),
                            subtitle: subtitleLines.isEmpty ? null : Text(subtitleLines.join('\n')),
                            trailing: diagnosis == null
                                ? null
                                : Icon(
                                    diagnosis.prediction == 'Referable DR'
                                        ? Icons.warning_amber_rounded
                                        : Icons.check_circle_outline,
                                    color: diagnosis.prediction == 'Referable DR'
                                        ? Theme.of(context).colorScheme.error
                                        : Theme.of(context).colorScheme.primary,
                                  ),
                            isThreeLine: subtitleLines.length > 1,
                          ),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final saved = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => ImageCaptureScreen(patient: _patient),
            ),
          );
          if (saved != true) return;
          if (!context.mounted) return;
          setState(_loadVisits);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Visit recorded')),
          );
        },
        icon: const Icon(Icons.add_a_photo),
        label: const Text('New Visit'),
      ),
    );
  }
}
