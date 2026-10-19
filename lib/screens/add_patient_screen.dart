import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../consent/consent_text.dart';
import '../db/database_helper.dart';
import '../models/patient.dart';
import '../services/consent_service.dart';
import '../utils/app_log.dart';
import '../utils/patient_validation.dart';
import '../widgets/consent_text_view.dart';

class AddPatientScreen extends StatefulWidget {
  const AddPatientScreen({super.key, this.existingPatient, this.consentService});

  /// When set, the form opens pre-filled in edit mode and updates this
  /// patient instead of creating a new one.
  final Patient? existingPatient;

  /// Defaults to [ConsentService.instance]. Injectable for tests.
  final ConsentService? consentService;

  bool get isEditing => existingPatient != null;

  @override
  State<AddPatientScreen> createState() => _AddPatientScreenState();
}

class _AddPatientScreenState extends State<AddPatientScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _nameController = TextEditingController(text: widget.existingPatient?.name);
  late final _ageController = TextEditingController(
    text: widget.existingPatient?.age.toString(),
  );
  late final _phoneController = TextEditingController(text: widget.existingPatient?.phone);

  late String _gender = widget.existingPatient?.gender ?? 'Male';
  bool _isSaving = false;

  /// The doctor's explicit confirmation. NEVER pre-ticked.
  bool _consentTicked = false;

  ConsentService get _consentService => widget.consentService ?? ConsentService.instance;

  @override
  void dispose() {
    _nameController.dispose();
    _ageController.dispose();
    _phoneController.dispose();
    super.dispose();
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  /// [withConsent] is only used when creating a patient: true saves the patient
  /// together with a recorded consent, false saves the patient with NO consent
  /// (offline-only screening).
  Future<void> _save({bool withConsent = false}) async {
    if (!_formKey.currentState!.validate()) return;

    final existing = widget.existingPatient;
    final Patient saved;

    if (existing == null) {
      // Consent first: if it cannot be recorded (nobody signed in), nothing is saved.
      ConsentRecord? consent;
      if (withConsent) {
        try {
          consent = _consentService.newConsentRecord();
        } on NoSignedInUserException {
          _showMessage(kNoSignedInUserMessage);
          return;
        }
      }

      setState(() => _isSaving = true);
      final patient = Patient(
        name: _nameController.text.trim(),
        age: int.parse(_ageController.text.trim()),
        gender: _gender,
        phone: _phoneController.text.trim(),
        createdAt: DateTime.now().toIso8601String(),
        consentGiven: consent != null,
        consentAt: consent?.at,
        consentVersion: consent?.version,
        consentRecordedBy: consent?.recordedBy,
      );
      try {
        // one insert: the patient and their consent are stored together or not at all
        final id = await DatabaseHelper.instance.insertPatient(patient);
        saved = Patient.fromMap({...patient.toMap(), 'id': id});
      } catch (e, st) {
        AppLog.w('save new patient', error: e, stack: st);
        if (!mounted) return;
        setState(() => _isSaving = false);
        _showMessage('Could not save the patient. Nothing was stored. Please try again.');
        return;
      }
    } else {
      setState(() => _isSaving = true);
      // consent fields are carried over untouched, and updatePatient writes profile columns only
      saved = existing.copyWithProfile(
        name: _nameController.text.trim(),
        age: int.parse(_ageController.text.trim()),
        gender: _gender,
        phone: _phoneController.text.trim(),
      );
      try {
        await DatabaseHelper.instance.updatePatient(saved);
      } catch (e, st) {
        AppLog.w('update patient', error: e, stack: st);
        if (!mounted) return;
        setState(() => _isSaving = false);
        _showMessage('Could not update the patient. Nothing was changed. Please try again.');
        return;
      }
    }

    if (!mounted) return;
    Navigator.of(context).pop(saved);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.isEditing ? 'Edit Patient' : 'Add Patient')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _nameController,
                decoration: const InputDecoration(labelText: 'Name'),
                keyboardType: TextInputType.name,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                inputFormatters: [LengthLimitingTextInputFormatter(kMaxNameLength)],
                validator: validatePatientName,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _ageController,
                decoration: const InputDecoration(labelText: 'Age'),
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
                validator: validatePatientAge,
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: _gender,
                decoration: const InputDecoration(labelText: 'Gender'),
                items: const [
                  DropdownMenuItem(value: 'Male', child: Text('Male')),
                  DropdownMenuItem(value: 'Female', child: Text('Female')),
                  DropdownMenuItem(value: 'Other', child: Text('Other')),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _gender = value);
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _phoneController,
                decoration: const InputDecoration(labelText: 'Phone'),
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.done,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9+\-\s().]')),
                  LengthLimitingTextInputFormatter(24),
                ],
                validator: validatePatientPhone,
              ),
              const SizedBox(height: 24),
              if (widget.isEditing)
                FilledButton(
                  key: const Key('update-patient'),
                  onPressed: _isSaving ? null : () => _save(),
                  child: _isSaving ? const _Spinner() : const Text('Update Patient'),
                )
              else ..._consentSection(context),
            ],
          ),
        ),
      ),
    );
  }

  /// The consent text, the (unticked) confirmation, and the two ways to save.
  List<Widget> _consentSection(BuildContext context) {
    return [
      Card(
        key: const Key('consent-card'),
        child: const Padding(
          padding: EdgeInsets.all(16),
          child: ConsentTextView(),
        ),
      ),
      const SizedBox(height: 8),
      CheckboxListTile(
        key: const Key('consent-checkbox'),
        value: _consentTicked,
        onChanged: _isSaving ? null : (value) => setState(() => _consentTicked = value ?? false),
        title: const Text(kConsentCheckboxLabel),
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: EdgeInsets.zero,
      ),
      const SizedBox(height: 8),
      FilledButton(
        key: const Key('save-with-consent'),
        onPressed: _isSaving || !_consentTicked ? null : () => _save(withConsent: true),
        child: _isSaving ? const _Spinner() : const Text('Save patient with consent'),
      ),
      const SizedBox(height: 8),
      OutlinedButton(
        key: const Key('save-without-consent'),
        onPressed: _isSaving ? null : () => _save(),
        child: const Text('Save without consent (on-device screening only)'),
      ),
      const SizedBox(height: 4),
      Text(
        'Without consent the patient can still be screened on this phone. '
        'Photos are not sent to the server, and consent can be recorded later.',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    ];
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2));
  }
}
