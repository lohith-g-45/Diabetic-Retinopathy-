import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../db/database_helper.dart';
import '../models/diagnosis.dart';
import '../models/image_record.dart';
import '../models/patient.dart';
import '../models/visit.dart';
import '../services/dr_inference_service.dart';
import '../services/online_grading_service.dart';

class ImageCaptureScreen extends StatefulWidget {
  const ImageCaptureScreen({super.key, required this.patient});

  final Patient patient;

  @override
  State<ImageCaptureScreen> createState() => _ImageCaptureScreenState();
}

class _ImageCaptureScreenState extends State<ImageCaptureScreen> {
  final _picker = ImagePicker();
  final _notesController = TextEditingController();

  XFile? _pickedFile;
  // 'captured' or 'uploaded' — the only thing that differs between the two
  // entry points. Everything past _pickImage treats the image identically
  // regardless of which button produced it (or, later, whatever produces
  // it from external hardware).
  String? _imageSourceValue;

  String _eyeSide = 'L';
  bool _isSaving = false;
  String _savingLabel = 'Save';

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _pickImage({
    required ImageSource source,
    required String sourceValue,
    required Permission permission,
  }) async {
    final status = await permission.request();
    if (!status.isGranted) {
      if (!mounted) return;
      final label = permission == Permission.camera ? 'Camera' : 'Photos';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$label permission is required to add a photo.'),
          action: status.isPermanentlyDenied
              ? SnackBarAction(label: 'Settings', onPressed: openAppSettings)
              : null,
        ),
      );
      return;
    }

    final picked = await _picker.pickImage(source: source, imageQuality: 90);
    if (picked == null) return; // user cancelled, not an error

    setState(() {
      _pickedFile = picked;
      _imageSourceValue = sourceValue;
    });
  }

  Future<String> _copyImageToAppStorage(XFile file, int visitId) async {
    final appDir = await getApplicationDocumentsDirectory();
    final imagesDir = Directory(p.join(appDir.path, 'retina_images'));
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }
    final ext = p.extension(file.path);
    final fileName = 'visit_${visitId}_${DateTime.now().millisecondsSinceEpoch}$ext';
    final newPath = p.join(imagesDir.path, fileName);
    await File(file.path).copy(newPath);
    return newPath;
  }

  /// Starts the optional online detailed grading in the background, after the
  /// offline result has been saved. Fire-and-forget: it never delays or changes
  /// the offline flow, and any problem here is swallowed. Returns true if a
  /// grading was started (so the dialog can mention it).
  Future<bool> _startOnlineGrading(int imageId, String imagePath) async {
    try {
      final service = OnlineGradingService.instance;
      if (!await service.willGrade()) return false;
      unawaited(service.enqueue(imageId, imagePath));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _save() async {
    if (_pickedFile == null || _imageSourceValue == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Capture or upload a retina image first.')),
      );
      return;
    }

    setState(() {
      _isSaving = true;
      _savingLabel = 'Saving...';
    });

    final visit = Visit(
      patientId: widget.patient.id!,
      visitDate: DateTime.now().toIso8601String().split('T').first,
      eyeSide: _eyeSide,
      notes: _notesController.text.trim().isEmpty ? null : _notesController.text.trim(),
    );
    final visitId = await DatabaseHelper.instance.insertVisit(visit);

    final savedPath = await _copyImageToAppStorage(_pickedFile!, visitId);

    final image = ImageRecord(
      visitId: visitId,
      localFilePath: savedPath,
      source: _imageSourceValue!,
      timestamp: DateTime.now().toIso8601String(),
    );
    final imageId = await DatabaseHelper.instance.insertImage(image);

    setState(() => _savingLabel = 'Analyzing...');

    DrPrediction? prediction;
    var onlineGradingStarted = false;
    try {
      prediction = await DrInferenceService.instance.predict(savedPath);
      final diagnosis = Diagnosis(
        imageId: imageId,
        prediction: prediction.label,
        confidence: prediction.confidence,
        modelVersion: DrInferenceService.modelVersion,
      );
      await DatabaseHelper.instance.insertDiagnosis(diagnosis);
      // The offline result is saved; only now may online grading start.
      onlineGradingStarted = await _startOnlineGrading(imageId, savedPath);
    } catch (e) {
      // Visit and image are already saved regardless — analysis failing
      // shouldn't lose the doctor's capture. Surface it and move on.
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved, but analysis failed: $e')),
        );
      }
    }

    if (!mounted) return;

    if (prediction != null) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: Icon(
            prediction!.label == 'Referable DR' ? Icons.warning_amber_rounded : Icons.check_circle_outline,
            color: prediction.label == 'Referable DR'
                ? Theme.of(dialogContext).colorScheme.error
                : Theme.of(dialogContext).colorScheme.primary,
            size: 40,
          ),
          title: Text(prediction.label),
          content: Text(
            'Confidence: ${(prediction.confidence * 100).toStringAsFixed(1)}%\n\n'
            'This is an on-device screening estimate, not a clinical diagnosis.'
            '${onlineGradingStarted ? '\n\nDetailed grading will appear in the visit.' : ''}',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }

    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('New Visit — ${widget.patient.name}')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _pickImage(
                      source: ImageSource.camera,
                      sourceValue: 'captured',
                      permission: Permission.camera,
                    ),
                    icon: const Icon(Icons.camera_alt),
                    label: const Text('Capture Photo'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _pickImage(
                      source: ImageSource.gallery,
                      sourceValue: 'uploaded',
                      permission: Permission.photos,
                    ),
                    icon: const Icon(Icons.photo_library),
                    label: const Text('Upload from Gallery'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            AspectRatio(
              aspectRatio: 1,
              child: Container(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                clipBehavior: Clip.antiAlias,
                child: _pickedFile == null
                    ? const Center(child: Text('No image selected yet'))
                    : Image.file(File(_pickedFile!.path), fit: BoxFit.cover),
              ),
            ),
            const SizedBox(height: 24),
            Text('Eye Side', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'L', label: Text('Left')),
                ButtonSegment(value: 'R', label: Text('Right')),
              ],
              selected: {_eyeSide},
              onSelectionChanged: (selection) {
                setState(() => _eyeSide = selection.first);
              },
            ),
            const SizedBox(height: 24),
            TextField(
              controller: _notesController,
              decoration: const InputDecoration(
                labelText: 'Notes (optional)',
                border: OutlineInputBorder(),
              ),
              maxLines: 3,
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _isSaving ? null : _save,
              child: _isSaving
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 12),
                        Text(_savingLabel),
                      ],
                    )
                  : const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }
}
