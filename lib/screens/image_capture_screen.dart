import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/patient.dart';
import '../services/visit_save_service.dart';
import '../utils/app_log.dart';

class ImageCaptureScreen extends StatefulWidget {
  const ImageCaptureScreen({
    super.key,
    required this.patient,
    this.saveService,
    this.pickImage,
    this.requestPermission,
  });

  final Patient patient;

  /// Defaults to [VisitSaveService.instance]. Injectable for tests.
  final VisitSaveService? saveService;

  /// Defaults to the real camera / gallery picker. Injectable for tests.
  final Future<XFile?> Function(ImageSource source)? pickImage;

  /// Defaults to the real runtime permission request. Injectable for tests.
  final Future<PermissionStatus> Function(Permission permission)? requestPermission;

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

  /// True once the visit is stored; the picker's temporary copy was then already
  /// removed by the save service.
  bool _saved = false;

  VisitSaveService get _service => widget.saveService ?? VisitSaveService.instance;

  @override
  void initState() {
    super.initState();
    _notesController.addListener(_onNotesChanged);
  }

  void _onNotesChanged() {
    if (mounted) setState(() {}); // "unsaved changes" depends on the notes
  }

  /// A photo or some notes that have not been saved.
  bool get _hasUnsavedWork => !_saved && (_pickedFile != null || _notesController.text.trim().isNotEmpty);

  Future<void> _askBeforeLeaving() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('leave-dialog'),
        title: const Text('Discard this visit?'),
        content: const Text('The photo and notes have not been saved. If you leave now they will be lost.'),
        actions: [
          TextButton(
            key: const Key('leave-keep'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep editing'),
          ),
          FilledButton(
            key: const Key('leave-discard'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _notesController.removeListener(_onNotesChanged);
    _notesController.dispose();
    // Leaving without saving: do not leave the picked photo in the cache.
    final leftover = _pickedFile;
    if (!_saved && leftover != null) unawaited(_service.discardPickedFile(leftover.path));
    unawaited(_service.sweepCache()); // and any other picker leftover
    super.dispose();
  }

  Future<XFile?> _defaultPick(ImageSource source) => _picker.pickImage(source: source, imageQuality: 90);

  Future<void> _pickImage({
    required ImageSource source,
    required String sourceValue,
    Permission? permission,
  }) async {
    try {
      // Only the camera needs a permission. The gallery uses Android's photo picker, which hands over just the
      // chosen photo and needs none (so a doctor who refused "Photos" is never blocked).
      if (permission != null) {
        final status = await (widget.requestPermission ?? (Permission p) => p.request())(permission);
        if (!status.isGranted) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Text('Camera permission is required to take a photo.'),
              action: status.isPermanentlyDenied
                  ? SnackBarAction(label: 'Settings', onPressed: openAppSettings)
                  : null,
            ),
          );
          return;
        }
      }

      final picked = await (widget.pickImage ?? _defaultPick)(source);
      if (picked == null) return; // user cancelled, not an error

      if (!mounted) {
        unawaited(_service.discardPickedFile(picked.path));
        return;
      }
      final previous = _pickedFile;
      setState(() {
        _pickedFile = picked;
        _imageSourceValue = sourceValue;
      });
      // the replaced photo is never saved: drop its temporary copy
      if (previous != null && previous.path != picked.path) {
        unawaited(_service.discardPickedFile(previous.path));
      }
    } catch (e, st) {
      // no camera, picker crashed, permission plugin failed, ...
      AppLog.w('pick image', error: e, stack: st);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            source == ImageSource.camera
                ? 'Could not open the camera. Please try again.'
                : 'Could not open the photo picker. Please try again.',
          ),
        ),
      );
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

    VisitSaveResult result;
    try {
      final notes = _notesController.text.trim();
      result = await _service.save(
        patientId: widget.patient.id!,
        eyeSide: _eyeSide,
        notes: notes.isEmpty ? null : notes,
        pickedPath: _pickedFile!.path,
        source: _imageSourceValue!,
        onAnalysisStarted: () {
          if (mounted) setState(() => _savingLabel = 'Analyzing...');
        },
      );
    } catch (e, st) {
      // the service does not throw; this is only a last line of defence
      AppLog.w('save visit (unexpected)', error: e, stack: st);
      result = const VisitSaveResult.failed();
    }

    if (!mounted) return;

    if (!result.saved) {
      // Nothing was stored. The picked photo is kept so Save can be tried again.
      setState(() {
        _isSaving = false;
        _savingLabel = 'Save';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(kSaveFailedMessage)),
      );
      return;
    }

    _saved = true;
    final prediction = result.prediction;
    if (prediction == null) {
      // Visit and image are saved; only the analysis failed (it can be re-run
      // from the visit screen).
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(kAnalysisFailedMessage)),
      );
    } else {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: Icon(
            prediction.label == 'Referable DR' ? Icons.warning_amber_rounded : Icons.check_circle_outline,
            color: prediction.label == 'Referable DR'
                ? Theme.of(dialogContext).colorScheme.error
                : Theme.of(dialogContext).colorScheme.primary,
            size: 40,
          ),
          title: Text(prediction.label),
          content: Text(
            'Confidence: ${(prediction.confidence * 100).toStringAsFixed(1)}%\n\n'
            'This is an on-device screening estimate, not a clinical diagnosis.'
            '${result.onlineGradingStarted ? '\n\nDetailed grading will appear in the visit.' : ''}',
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
    return PopScope<Object?>(
      // Back button / back gesture: ask first when there is unsaved work; never while saving.
      canPop: !_hasUnsavedWork && !_isSaving,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || _isSaving) return;
        _askBeforeLeaving();
      },
      child: _buildScaffold(context),
    );
  }

  Widget _buildScaffold(BuildContext context) {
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
                    : Image.file(
                        File(_pickedFile!.path),
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) =>
                            const Center(child: Icon(Icons.broken_image, size: 48)),
                      ),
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
