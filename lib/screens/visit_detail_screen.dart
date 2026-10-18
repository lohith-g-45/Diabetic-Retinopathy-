import 'dart:io';

import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/diagnosis.dart';
import '../models/image_record.dart';
import '../models/visit.dart';
import '../utils/date_format.dart';
import '../widgets/online_grading_card.dart';

typedef _VisitData = ({List<ImageRecord> images, Diagnosis? diagnosis});

/// Full-size view of a single visit's captured image alongside its
/// diagnosis label, confidence, and model version — the detail behind the
/// thumbnail shown in the Patient Profile's visit history list.
class VisitDetailScreen extends StatefulWidget {
  const VisitDetailScreen({super.key, required this.visit});

  final Visit visit;

  @override
  State<VisitDetailScreen> createState() => _VisitDetailScreenState();
}

class _VisitDetailScreenState extends State<VisitDetailScreen> {
  late Future<_VisitData> _dataFuture;
  bool _isDeleting = false;

  @override
  void initState() {
    super.initState();
    _dataFuture = _load();
  }

  Future<_VisitData> _load() async {
    final images = await DatabaseHelper.instance.getImagesForVisit(widget.visit.id!);
    Diagnosis? diagnosis;
    if (images.isNotEmpty && images.first.id != null) {
      diagnosis = await DatabaseHelper.instance.getDiagnosisForImage(images.first.id!);
    }
    return (images: images, diagnosis: diagnosis);
  }

  Future<void> _confirmDeleteVisit() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this visit?'),
        content: const Text(
          'This permanently removes the image and diagnosis recorded for '
          'this visit. This cannot be undone.',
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
    await DatabaseHelper.instance.deleteVisit(widget.visit.id!);

    if (!mounted) return;
    Navigator.of(context).pop('deleted');
  }

  @override
  Widget build(BuildContext context) {
    final visit = widget.visit;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text('${formatDisplayDate(visit.visitDate)} — Eye: ${visit.eyeSide}'),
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
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Delete visit',
              onPressed: _confirmDeleteVisit,
            ),
        ],
      ),
      body: FutureBuilder<_VisitData>(
        future: _dataFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          final images = snapshot.data?.images ?? const <ImageRecord>[];
          final diagnosis = snapshot.data?.diagnosis;
          final isReferable = diagnosis?.prediction == 'Referable DR';

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: Container(
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: images.isEmpty
                      ? const Center(child: Text('No image available'))
                      : Image.file(
                          File(images.first.localFilePath),
                          fit: BoxFit.contain,
                          errorBuilder: (context, error, stackTrace) =>
                              const Center(child: Icon(Icons.broken_image, size: 48)),
                        ),
                ),
              ),
              const SizedBox(height: 16),
              if (diagnosis != null)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Icon(
                          isReferable ? Icons.warning_amber_rounded : Icons.check_circle_outline,
                          color: isReferable ? colorScheme.error : colorScheme.primary,
                          size: 32,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                diagnosis.prediction,
                                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Confidence: ${(diagnosis.confidence * 100).toStringAsFixed(1)}%',
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Model: ${diagnosis.modelVersion}',
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No diagnosis recorded for this visit.'),
                  ),
                ),
              // Online detailed grading sits BELOW the unchanged offline result.
              if (diagnosis != null && images.isNotEmpty && images.first.id != null) ...[
                const SizedBox(height: 8),
                OnlineGradingCard(
                  imageId: images.first.id!,
                  imagePath: images.first.localFilePath,
                  diagnosis: diagnosis,
                ),
              ],
              if (images.isNotEmpty) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    'Source: ${images.first.source == 'captured' ? 'Camera capture' : 'Gallery upload'}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (visit.notes != null && visit.notes!.isNotEmpty) ...[
                const SizedBox(height: 16),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Notes', style: Theme.of(context).textTheme.titleSmall),
                        const SizedBox(height: 8),
                        Text(visit.notes!),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
