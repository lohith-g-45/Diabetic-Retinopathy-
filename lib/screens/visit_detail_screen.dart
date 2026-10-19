import 'dart:io';

import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/diagnosis.dart';
import '../models/image_record.dart';
import '../models/patient.dart';
import '../models/visit.dart';
import '../services/consent_gate.dart';
import '../services/consent_service.dart';
import '../services/online_grading_service.dart' show OnlineGradingStatusSource;
import '../services/uncertainty_check.dart';
import '../services/visit_save_service.dart';
import '../utils/app_log.dart';
import '../utils/date_format.dart';
import '../utils/eye_label.dart';
import '../widgets/error_retry_view.dart';
import '../widgets/online_grading_card.dart';
import 'consent_screen.dart';

typedef _VisitData = ({List<ImageRecord> images, Diagnosis? diagnosis, Patient? patient});

/// Full-size view of a single visit's captured image alongside its
/// diagnosis label, confidence, and model version — the detail behind the
/// thumbnail shown in the Patient Profile's visit history list.
class VisitDetailScreen extends StatefulWidget {
  const VisitDetailScreen({
    super.key,
    required this.visit,
    this.onlineGradingSource,
    this.saveService,
    this.consentService,
  });

  final Visit visit;

  /// Where the online card gets its state from; null = the real service.
  /// Exists so tests can drive the card.
  final OnlineGradingStatusSource? onlineGradingSource;

  /// Used by "Analyse again". Defaults to [VisitSaveService.instance]; injectable for tests.
  final VisitSaveService? saveService;

  /// Used by the consent step opened from the online card. Defaults to [ConsentService.instance].
  final ConsentService? consentService;

  @override
  State<VisitDetailScreen> createState() => _VisitDetailScreenState();
}

class _VisitDetailScreenState extends State<VisitDetailScreen> {
  late Future<_VisitData> _dataFuture;
  bool _isDeleting = false;
  bool _isAnalysing = false;

  /// The online result the card is currently showing (stored or live), or null.
  /// Only used to decide whether to show the uncertainty banner.
  List<double>? _onlineProbabilities;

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
    // The patient's consent decides what the online card offers. If it cannot be
    // read, the card behaves as "no consent" (the service-level gate decides anyway).
    Patient? patient;
    try {
      patient = await DatabaseHelper.instance.getPatient(widget.visit.patientId);
    } catch (e, st) {
      AppLog.w('load patient for consent', error: e, stack: st);
    }
    return (images: images, diagnosis: diagnosis, patient: patient);
  }

  Future<void> _recordConsent(Patient patient) async {
    final recorded = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ConsentScreen(patient: patient, consentService: widget.consentService)),
    );
    if (recorded != true || !mounted) return;
    // (braces on purpose: a setState callback must not return the Future)
    setState(() {
      _dataFuture = _load();
    });
  }

  /// Re-runs the on-device analysis for a visit whose first analysis failed.
  Future<void> _analyseAgain(ImageRecord image) async {
    if (image.id == null) return;
    setState(() => _isAnalysing = true);
    AnalysisOutcome outcome;
    try {
      outcome = await (widget.saveService ?? VisitSaveService.instance).analyseExisting(image.id!, image.localFilePath);
    } catch (e, st) {
      AppLog.w('analyse again (unexpected)', error: e, stack: st);
      outcome = const AnalysisOutcome(failed: true, onlineGradingStarted: false);
    }
    if (!mounted) return;
    if (outcome.failed) {
      setState(() => _isAnalysing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('The photo could not be analysed. Please try again.')),
      );
      return;
    }
    setState(() {
      _isAnalysing = false;
      _dataFuture = _load();
    });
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
    try {
      await DatabaseHelper.instance.deleteVisit(widget.visit.id!);
    } catch (e, st) {
      AppLog.w('delete visit', error: e, stack: st);
      if (!mounted) return;
      setState(() => _isDeleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not delete the visit. Nothing was changed. Please try again.')),
      );
      return;
    }

    if (!mounted) return;
    Navigator.of(context).pop('deleted');
  }

  void _onOnlineResolved(List<double>? probabilities) {
    if (!mounted) return;
    setState(() => _onlineProbabilities = probabilities);
  }

  @override
  Widget build(BuildContext context) {
    final visit = widget.visit;
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text('${formatDisplayDate(visit.visitDate)} — Eye: ${eyeLabel(visit.eyeSide)}'),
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
          if (snapshot.hasError) {
            AppLog.w('load visit', error: snapshot.error);
            return ErrorRetryView(
              message: 'Could not load this visit. Please try again.',
              onRetry: () => setState(() {
                _dataFuture = _load();
              }),
            );
          }

          final images = snapshot.data?.images ?? const <ImageRecord>[];
          final diagnosis = snapshot.data?.diagnosis;
          final isReferable = diagnosis?.prediction == 'Referable DR';
          final uncertainty = diagnosis == null
              ? null
              : assessUncertainty(
                  offlineLabel: diagnosis.prediction,
                  offlineConfidence: diagnosis.confidence,
                  onlineProbabilities: _onlineProbabilities,
                );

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
              if (uncertainty != null && uncertainty.isUncertain) ...[
                UncertaintyBanner(
                  reasons: uncertainty.reasons,
                  hasOnlineResult: _onlineProbabilities != null,
                ),
                const SizedBox(height: 12),
              ],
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
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('No diagnosis recorded for this visit.'),
                        if (images.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          FilledButton.tonal(
                            key: const Key('analyse-again'),
                            onPressed: _isAnalysing ? null : () => _analyseAgain(images.first),
                            child: _isAnalysing
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Text('Analyse again'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              // Online detailed grading sits BELOW the unchanged offline result.
              if (diagnosis != null && images.isNotEmpty && images.first.id != null) ...[
                const SizedBox(height: 8),
                OnlineGradingCard(
                  imageId: images.first.id!,
                  imagePath: images.first.localFilePath,
                  diagnosis: diagnosis,
                  consent: snapshot.data?.patient?.consentStatus ?? ConsentStatus.notRecorded,
                  onRecordConsent: snapshot.data?.patient == null ? null : () => _recordConsent(snapshot.data!.patient!),
                  service: widget.onlineGradingSource,
                  onResolved: _onOnlineResolved,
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

/// Amber warning shown above the offline result when the results may not be
/// reliable. Wording is deliberately neutral: it is not a diagnosis.
class UncertaintyBanner extends StatelessWidget {
  const UncertaintyBanner({super.key, required this.reasons, this.hasOnlineResult = true});

  final List<UncertaintyReason> reasons;

  /// False when only the on-device result exists. Then the only possible reason
  /// is a borderline on-device result, and the headline says exactly that.
  final bool hasOnlineResult;

  static const String headline =
      'Uncertain result. The two models disagree or are not confident. '
      'Do not rely on this result alone; consider referral for clinical review.';

  static const String headlineOnDeviceOnly =
      'Uncertain result. The on-device model is not confident. '
      'Do not rely on this result alone; consider referral for clinical review.';

  static String reasonText(UncertaintyReason reason) {
    switch (reason) {
      case UncertaintyReason.disagreement:
        return 'The on-device and online results disagree.';
      case UncertaintyReason.onlineLowConfidence:
        return 'The online result is not confident in any single grade.';
      case UncertaintyReason.offlineBorderline:
        return 'The on-device result is close to the decision line.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final background = dark ? const Color(0xFF4A3A00) : const Color(0xFFFFF1C2);
    final foreground = dark ? const Color(0xFFFFE9A3) : const Color(0xFF5C4300);
    final border = dark ? const Color(0xFFB38600) : const Color(0xFFE0A800);
    // The on-device-only headline already is the reason, so no extra lines.
    final onDeviceOnly = !hasOnlineResult &&
        reasons.length == 1 &&
        reasons.single == UncertaintyReason.offlineBorderline;

    return Container(
      key: const Key('uncertainty-banner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: foreground),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  onDeviceOnly ? headlineOnDeviceOnly : headline,
                  key: const Key('uncertainty-banner-text'),
                  style: TextStyle(color: foreground, fontWeight: FontWeight.w600),
                ),
                if (!onDeviceOnly)
                  for (final reason in reasons) ...[
                    const SizedBox(height: 4),
                    Text(reasonText(reason), style: TextStyle(color: foreground)),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
