import 'dart:io';

import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/diagnosis.dart';
import '../models/image_record.dart';
import '../models/patient.dart';
import '../models/visit.dart';
import '../services/consent_gate.dart';
import '../services/consent_service.dart';
import '../utils/app_log.dart';
import '../utils/date_format.dart';
import '../utils/eye_label.dart';
import '../widgets/error_retry_view.dart';
import 'add_patient_screen.dart';
import 'consent_screen.dart';
import 'image_capture_screen.dart';
import 'visit_detail_screen.dart';

typedef _VisitExtras = ({List<ImageRecord> images, Diagnosis? diagnosis});

class PatientDetailScreen extends StatefulWidget {
  const PatientDetailScreen({super.key, required this.patient, this.consentService});

  final Patient patient;

  /// Defaults to [ConsentService.instance]. Injectable for tests.
  final ConsentService? consentService;

  @override
  State<PatientDetailScreen> createState() => _PatientDetailScreenState();
}

class _PatientDetailScreenState extends State<PatientDetailScreen> {
  late Patient _patient = widget.patient;
  late Future<List<Visit>> _visitsFuture;
  bool _isDeleting = false;

  ConsentService get _consentService => widget.consentService ?? ConsentService.instance;

  @override
  void initState() {
    super.initState();
    _loadVisits();
  }

  void _loadVisits() {
    _visitsFuture = DatabaseHelper.instance.getVisitsForPatient(_patient.id!, newestFirst: true);
  }

  Future<void> _editPatient() async {
    final updated = await Navigator.of(context).push<Patient>(
      MaterialPageRoute(builder: (_) => AddPatientScreen(existingPatient: _patient)),
    );
    if (updated == null) return;
    if (!mounted) return;
    setState(() => _patient = updated);
    await _reloadPatient(); // consent is never edited here: show what the database holds
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Patient updated')),
    );
  }

  Future<void> _reloadPatient() async {
    try {
      final fresh = await DatabaseHelper.instance.getPatient(_patient.id!);
      if (fresh != null && mounted) setState(() => _patient = fresh);
    } catch (e, st) {
      AppLog.w('reload patient', error: e, stack: st);
    }
  }

  Future<void> _recordConsent() async {
    final recorded = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ConsentScreen(patient: _patient, consentService: widget.consentService)),
    );
    if (recorded != true || !mounted) return;
    await _reloadPatient();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Consent recorded')));
  }

  Future<void> _confirmWithdrawConsent() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Withdraw consent?'),
        content: Text(
          'Online detailed grading will stop for ${_patient.name}. Their existing records '
          'stay on this phone; use "Delete Patient" to remove them.',
        ),
        actions: [
          TextButton(
            key: const Key('withdraw-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('withdraw-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Withdraw'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await _consentService.withdraw(_patient.id!);
    } catch (e, st) {
      AppLog.w('withdraw consent', error: e, stack: st);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(kConsentSaveFailedMessage)));
      return;
    }
    await _reloadPatient();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Consent withdrawn')));
  }

  /// Consent status line plus the matching action.
  Widget _consentCard(BuildContext context) {
    final p = _patient;
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    final String status;
    switch (p.consentStatus) {
      case ConsentStatus.given:
        final when = p.consentAt == null ? '' : ' on ${formatDisplayDate(p.consentAt!)}';
        final version = p.consentVersion == null ? '' : ' (consent text ${p.consentVersion})';
        status = 'Given$when$version';
      case ConsentStatus.withdrawn:
        final when = p.consentWithdrawnAt == null ? '' : ' on ${formatDisplayDate(p.consentWithdrawnAt!)}';
        status = 'Withdrawn$when. Online grading is off for this patient.';
      case ConsentStatus.notRecorded:
        status = 'Not recorded. Online grading is off for this patient.';
    }
    final given = p.consentStatus == ConsentStatus.given;
    return Card(
      key: const Key('consent-status-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(given ? Icons.verified_user_outlined : Icons.lock_outline, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text('Consent', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 8),
            Text(status, key: const Key('consent-status')),
            const SizedBox(height: 4),
            Text('On-device screening does not need consent.', style: muted),
            const SizedBox(height: 8),
            if (given && !p.consentAllowsSharing) ...[
              Text(
                'This consent (text ${p.consentVersion ?? 'unknown'}) covers online grading but not sharing '
                'de-identified results. Record consent again to cover sharing.',
                key: const Key('consent-old-version-note'),
                style: muted,
              ),
              const SizedBox(height: 8),
            ],
            if (given)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    key: const Key('consent-withdraw-button'),
                    onPressed: _confirmWithdrawConsent,
                    child: const Text('Withdraw consent'),
                  ),
                  if (!p.consentAllowsSharing)
                    FilledButton.tonal(
                      key: const Key('consent-rerecord-button'),
                      onPressed: _recordConsent,
                      child: const Text('Record consent again'),
                    ),
                ],
              )
            else
              FilledButton.tonal(
                key: const Key('consent-record-button'),
                onPressed: _recordConsent,
                child: const Text('Record consent'),
              ),
          ],
        ),
      ),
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
    try {
      await DatabaseHelper.instance.deletePatient(_patient.id!);
    } catch (e, st) {
      AppLog.w('delete patient', error: e, stack: st);
      if (!mounted) return;
      setState(() => _isDeleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not delete the patient. Nothing was changed. Please try again.')),
      );
      return;
    }

    if (!mounted) return;
    Navigator.of(context).pop('deleted');
  }

  Future<_VisitExtras> _loadVisitExtras(int visitId) async {
    try {
      final images = await DatabaseHelper.instance.getImagesForVisit(visitId);
      Diagnosis? diagnosis;
      if (images.isNotEmpty && images.first.id != null) {
        diagnosis = await DatabaseHelper.instance.getDiagnosisForImage(images.first.id!);
      }
      return (images: images, diagnosis: diagnosis);
    } catch (e, st) {
      // one visit's photo/result failing to load must not break the whole list: show the visit without them
      AppLog.w('load visit photo and result', error: e, stack: st);
      return (images: const <ImageRecord>[], diagnosis: null);
    }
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
      // One scrolling page (profile, consent, visit history): with big text the fixed cards would otherwise
      // leave no room for the list.
      body: ListView(
        padding: const EdgeInsets.only(bottom: 88), // room for the "New Visit" button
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
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: _consentCard(context),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text('Visit History', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
          const SizedBox(height: 8),
          FutureBuilder<List<Visit>>(
              future: _visitsFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
                }
                if (snapshot.hasError) {
                  AppLog.w('load visit list', error: snapshot.error);
                  return ErrorRetryView(
                    message: 'Could not load the visits. Please try again.',
                    onRetry: () => setState(_loadVisits),
                  );
                }
                final visits = snapshot.data ?? [];
                if (visits.isEmpty) {
                  return const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: Text('No visits recorded yet.', textAlign: TextAlign.center)),
                  );
                }
                return ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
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
                              '${formatDisplayDate(visit.visitDate)} — Eye: ${eyeLabel(visit.eyeSide)}',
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
