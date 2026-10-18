import 'package:flutter/material.dart';

import '../consent/consent_text.dart';
import '../models/patient.dart';
import '../services/consent_service.dart';
import '../utils/app_log.dart';
import '../widgets/consent_text_view.dart';

/// Records consent for an EXISTING patient (from the patient screen, or from the
/// online-grading card). The doctor reads the text to the patient and must tick
/// the confirmation: it is never pre-ticked. Pops `true` once consent is stored.
class ConsentScreen extends StatefulWidget {
  const ConsentScreen({super.key, required this.patient, this.consentService});

  final Patient patient;

  /// Defaults to [ConsentService.instance]. Injectable for tests.
  final ConsentService? consentService;

  @override
  State<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends State<ConsentScreen> {
  bool _ticked = false; // never pre-ticked
  bool _busy = false;

  ConsentService get _service => widget.consentService ?? ConsentService.instance;

  Future<void> _record() async {
    setState(() => _busy = true);
    String? message;
    try {
      await _service.record(widget.patient.id!);
    } on NoSignedInUserException {
      message = kNoSignedInUserMessage;
    } catch (e, st) {
      AppLog.w('record consent', error: e, stack: st);
      message = kConsentSaveFailedMessage;
    }
    if (!mounted) return;
    if (message != null) {
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Patient consent')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(widget.patient.name, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 16),
          const ConsentTextView(),
          const SizedBox(height: 8),
          CheckboxListTile(
            key: const Key('consent-checkbox'),
            value: _ticked,
            onChanged: _busy ? null : (value) => setState(() => _ticked = value ?? false),
            title: const Text(kConsentCheckboxLabel),
            controlAffinity: ListTileControlAffinity.leading,
            contentPadding: EdgeInsets.zero,
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const Key('consent-record'),
            onPressed: _ticked && !_busy ? _record : null,
            child: _busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Record consent'),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const Key('consent-cancel'),
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }
}
