import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/diagnosis.dart';
import '../services/consent_gate.dart';
import '../services/online_grading_client.dart';
import '../services/online_grading_service.dart';
import '../services/uncertainty_check.dart' show kOnlineLowConfidenceBelow;

/// After this long without an answer the card explains that the free server
/// may be waking up.
const Duration serverWakeNoticeAfter = Duration(seconds: 10);

// ---------------------------------------------------------------------------
// What the card shows (pure data, decided by [resolveOnlineCard])
// ---------------------------------------------------------------------------

sealed class OnlineCardData {
  const OnlineCardData();
}

/// Online grading is switched off (and this image has no stored online grade).
class OnlineCardOff extends OnlineCardData {
  const OnlineCardOff();
}

/// Switched on, but this build has no server key.
class OnlineCardNotConfigured extends OnlineCardData {
  const OnlineCardNotConfigured();
}

/// Switched on, nothing stored, nothing running, nothing failed - e.g. the app
/// was restarted, or the photo was saved while the switch was off.
class OnlineCardNotGraded extends OnlineCardData {
  const OnlineCardNotGraded();
}

/// The switch is on and a key is present, but the patient has no consent on
/// record (never recorded, or withdrawn): nothing is uploaded.
class OnlineCardConsentNeeded extends OnlineCardData {
  const OnlineCardConsentNeeded({required this.withdrawn});

  /// True if consent was given once and withdrawn (it can be recorded again).
  final bool withdrawn;
}

class OnlineCardWaiting extends OnlineCardData {
  const OnlineCardWaiting(this.elapsed);
  final Duration elapsed;
  bool get showWakeNotice => elapsed >= serverWakeNoticeAfter;
}

class OnlineCardDone extends OnlineCardData {
  const OnlineCardDone({
    required this.topClass,
    required this.probabilities,
    required this.modelVersion,
  });

  final String topClass;
  final Map<String, double> probabilities;
  final String? modelVersion;
}

class OnlineCardFailed extends OnlineCardData {
  const OnlineCardFailed({required this.message, required this.canRetry});
  final String message;
  final bool canRetry;
}

/// Plain-language reason for a failed attempt.
String onlineFailureMessage(OnlineGradingState state) {
  final offlineHint = state.deviceLooksOffline ? ' The phone also looks offline.' : '';
  switch (state.failure) {
    case OnlineFailure.notConfigured:
      return 'Online grading is not available in this build (no server key).';
    case OnlineFailure.photoTooLarge:
      return 'This photo is too large for online grading.';
    case OnlineFailure.unreadablePhoto:
      return 'The photo file could not be read.';
    case OnlineFailure.unauthorized:
      return 'The server did not accept this app\'s key.';
    case OnlineFailure.badImage:
      return 'The server could not read this photo.';
    case OnlineFailure.serverTooLarge:
      return 'The server says this photo is too large.';
    case OnlineFailure.serverError:
      final code = state.statusCode;
      return 'The server had a problem${code != null ? ' (code $code)' : ''}. Try again in a moment.';
    case OnlineFailure.timeout:
      return 'The server did not answer in time.$offlineHint';
    case OnlineFailure.noNetwork:
      return 'Could not reach the server.$offlineHint';
    case OnlineFailure.saveFailed:
      return 'The server answered, but the result could not be saved on this phone.';
    case OnlineFailure.consentRequired:
      return 'Patient consent is needed for online grading.';
    case OnlineFailure.consentCheckFailed:
      return 'Could not check patient consent, so nothing was sent. Please try again.';
    case null:
      return 'Online grading did not finish.';
  }
}

/// Retrying cannot help for these; the photo or the build must change.
bool _retryCanHelp(OnlineFailure? failure) =>
    failure != OnlineFailure.notConfigured &&
    failure != OnlineFailure.photoTooLarge &&
    failure != OnlineFailure.unreadablePhoto;
// (consentRequired is retryable: the consent may have been recorded since.)

/// Decides what the card shows. Precedence: running > a stored/just-finished
/// result > off > not configured > consent needed > failed > not graded yet.
///
/// [consent] is the patient's consent as the screen last read it. The real gate
/// is in [OnlineGradingService]; this only decides what to tell the doctor.
OnlineCardData resolveOnlineCard({
  required bool enabled,
  required bool configured,
  required ConsentStatus consent,
  required OnlineGradingState state,
  required Diagnosis diagnosis,
  required DateTime now,
}) {
  if (state.isRunning) {
    final started = state.startedAt ?? now;
    final elapsed = now.difference(started);
    return OnlineCardWaiting(elapsed.isNegative ? Duration.zero : elapsed);
  }

  final fresh = state.phase == OnlineGradingPhase.done ? state.result : null;
  if (fresh != null || diagnosis.hasOnlineGrade) {
    final grade = fresh?.topClass ?? diagnosis.detailedGrade!;
    final probabilities = fresh?.probabilities ?? diagnosis.classProbabilities!;
    return OnlineCardDone(
      topClass: grade,
      probabilities: probabilities,
      modelVersion: fresh?.modelVersion ?? diagnosis.onlineModelVersion,
    );
  }

  if (!enabled) return const OnlineCardOff();
  if (!configured) return const OnlineCardNotConfigured();
  if (consent != ConsentStatus.given) {
    return OnlineCardConsentNeeded(withdrawn: consent == ConsentStatus.withdrawn);
  }
  if (state.phase == OnlineGradingPhase.failed) {
    return OnlineCardFailed(
      message: onlineFailureMessage(state),
      canRetry: _retryCanHelp(state.failure),
    );
  }
  return const OnlineCardNotGraded();
}

// ---------------------------------------------------------------------------
// The card (presentation only)
// ---------------------------------------------------------------------------

class OnlineGradingCardView extends StatelessWidget {
  const OnlineGradingCardView({super.key, required this.data, this.onRetry, this.onRecordConsent});

  final OnlineCardData data;

  /// Used by the "Record consent" button of the consent-needed state.
  final VoidCallback? onRecordConsent;

  /// Used by the Retry / "Grade online" buttons.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.cloud_outlined, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Detailed grading (online)',
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _body(context),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    switch (data) {
      case OnlineCardOff():
        return Text(
          'Off. Turn on "Online detailed grading" in Settings to get a five-grade result for new photos.',
          key: const Key('online-card-off'),
          style: muted,
        );

      case OnlineCardNotConfigured():
        return Text(
          'Not available in this build (no server key).',
          key: const Key('online-card-not-configured'),
          style: muted,
        );

      case OnlineCardConsentNeeded():
        return Column(
          key: const Key('online-card-consent-needed'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lock_outline, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                const Expanded(child: Text('Patient consent is needed for online grading')),
              ],
            ),
            const SizedBox(height: 4),
            Text('Nothing has been sent. The on-device result above is not affected.', style: muted),
            const SizedBox(height: 8),
            FilledButton.tonal(
              key: const Key('online-card-record-consent'),
              onPressed: onRecordConsent,
              child: const Text('Record consent'),
            ),
          ],
        );

      case OnlineCardNotGraded():
        return Column(
          key: const Key('online-card-not-graded'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Not graded online yet.', style: muted),
            const SizedBox(height: 8),
            FilledButton.tonal(
              key: const Key('online-card-grade'),
              onPressed: onRetry,
              child: const Text('Grade online'),
            ),
          ],
        );

      case OnlineCardWaiting(:final showWakeNotice):
        return Column(
          key: const Key('online-card-waiting'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 12),
                Text('Grading online...'),
              ],
            ),
            if (showWakeNotice) ...[
              const SizedBox(height: 8),
              Text(
                'Waking up the server, this can take about a minute',
                key: const Key('online-card-wake-notice'),
                style: muted,
              ),
            ],
          ],
        );

      case OnlineCardFailed(:final message, :final canRetry):
        return Column(
          key: const Key('online-card-failed'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, size: 20, color: theme.colorScheme.error),
                const SizedBox(width: 8),
                Expanded(child: Text(message, key: const Key('online-card-failed-message'))),
              ],
            ),
            if (canRetry) ...[
              const SizedBox(height: 8),
              OutlinedButton(
                key: const Key('online-card-retry'),
                onPressed: onRetry,
                child: const Text('Retry'),
              ),
            ],
          ],
        );

      case OnlineCardDone():
        return _done(context, data as OnlineCardDone);
    }
  }

  Widget _done(BuildContext context, OnlineCardDone d) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    return Column(
      key: const Key('online-card-done'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          // Below 50% the top class is a best guess, not a confident answer.
          _topProbability(d) < kOnlineLowConfidenceBelow ? 'Most likely: ${d.topClass}' : d.topClass,
          key: const Key('online-card-top-class'),
          style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        for (final name in onlineClassNames) _bar(context, name, d.probabilities[name] ?? 0, name == d.topClass),
        const SizedBox(height: 8),
        Text(
          'Severe and Proliferative are the least reliable classes.',
          key: const Key('online-card-reliability-note'),
          style: muted,
        ),
        if (d.modelVersion != null) ...[
          const SizedBox(height: 4),
          Text('Online model: ${d.modelVersion}', style: muted),
        ],
      ],
    );
  }

  /// Highest of the five class probabilities (a missing class counts as 0, as
  /// in the bars).
  static double _topProbability(OnlineCardDone d) {
    var top = 0.0;
    for (final name in onlineClassNames) {
      final p = d.probabilities[name] ?? 0;
      if (p > top) top = p;
    }
    return top;
  }

  Widget _bar(BuildContext context, String name, double p, bool isTop) {
    final theme = Theme.of(context);
    final value = p.clamp(0.0, 1.0);
    // the label and percentage columns grow with the text size, so big text does not spill out of them
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 104 * textScale,
            child: Text(
              name,
              style: TextStyle(fontWeight: isTop ? FontWeight.bold : FontWeight.normal),
            ),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                key: Key('online-bar-$name'),
                value: value,
                minHeight: 10,
                color: isTop ? theme.colorScheme.primary : theme.colorScheme.outline,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
              ),
            ),
          ),
          SizedBox(
            width: 58 * textScale,
            child: Text(
              '${(value * 100).toStringAsFixed(1)}%',
              textAlign: TextAlign.right,
              style: TextStyle(fontWeight: isTop ? FontWeight.bold : FontWeight.normal),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The live card: wires the view to the service
// ---------------------------------------------------------------------------

class OnlineGradingCard extends StatefulWidget {
  const OnlineGradingCard({
    super.key,
    required this.imageId,
    required this.imagePath,
    required this.diagnosis,
    required this.consent,
    this.onRecordConsent,
    this.service,
    this.loadDiagnosis,
    this.now,
    this.onResolved,
  });

  final int imageId;
  final String imagePath;
  final Diagnosis diagnosis;

  /// The patient's consent as the screen last read it (decides what is shown).
  final ConsentStatus consent;

  /// Opens the consent step; shown as a button when consent is needed.
  final VoidCallback? onRecordConsent;

  /// Defaults to [OnlineGradingService.instance].
  final OnlineGradingStatusSource? service;

  /// Re-reads the diagnosis after a grading finishes. Defaults to the database.
  final Future<Diagnosis?> Function(int imageId)? loadDiagnosis;

  /// Clock, injectable for tests.
  final DateTime Function()? now;

  /// Called (after the frame, never during build) whenever the online result
  /// shown by this card changes: with the five probabilities in the order of
  /// [onlineClassNames] when a stored or live result is shown, and with null
  /// when the card shows anything else (waiting, failed, off, not graded).
  /// Nothing is reported while the card has never shown a result.
  final ValueChanged<List<double>?>? onResolved;

  @override
  State<OnlineGradingCard> createState() => _OnlineGradingCardState();
}

class _OnlineGradingCardState extends State<OnlineGradingCard> {
  late final OnlineGradingStatusSource _service = widget.service ?? OnlineGradingService.instance;
  late ValueListenable<OnlineGradingState> _state;
  late Diagnosis _diagnosis = widget.diagnosis;
  bool _enabled = false;
  Timer? _ticker;
  List<double>? _reported; // what the latest build shows
  List<double>? _delivered; // what onResolved last received

  DateTime _now() => (widget.now ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _state = _service.stateFor(widget.imageId);
    _state.addListener(_onStateChanged);
    _syncTicker();
    _loadEnabled();
  }

  @override
  void dispose() {
    _state.removeListener(_onStateChanged);
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _loadEnabled() async {
    bool enabled;
    try {
      enabled = await _service.isEnabled();
    } catch (_) {
      enabled = false;
    }
    if (!mounted) return;
    setState(() => _enabled = enabled);
  }

  void _onStateChanged() {
    _syncTicker();
    if (_state.value.phase == OnlineGradingPhase.done) _reloadDiagnosis();
    if (mounted) setState(() {});
  }

  /// A one-second tick only while a grading is running, so the "waking up the
  /// server" note can appear after 10 s without any other trigger.
  void _syncTicker() {
    if (_state.value.isRunning) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  Future<void> _reloadDiagnosis() async {
    try {
      final loader = widget.loadDiagnosis ?? DatabaseHelper.instance.getDiagnosisForImage;
      final fresh = await loader(widget.imageId);
      if (fresh != null && mounted) setState(() => _diagnosis = fresh);
    } catch (_) {
      // the in-memory result is already on screen; nothing to do
    }
  }

  void _retry() {
    // One explicit attempt; the card follows the service's state.
    unawaited(_service.gradeNow(widget.imageId, widget.imagePath));
  }

  @override
  Widget build(BuildContext context) {
    final data = resolveOnlineCard(
      enabled: _enabled,
      configured: _service.isConfigured,
      state: _state.value,
      diagnosis: _diagnosis,
      now: _now(),
      consent: widget.consent,
    );
    _report(data);
    return OnlineGradingCardView(data: data, onRetry: _retry, onRecordConsent: widget.onRecordConsent);
  }

  /// Tells the parent about the online result this build is showing, once per
  /// change, and only after the frame so the parent may call setState.
  void _report(OnlineCardData data) {
    if (widget.onResolved == null) return;
    final now = data is OnlineCardDone
        ? [for (final name in onlineClassNames) data.probabilities[name] ?? 0.0]
        : null;
    if (listEquals(now, _reported)) return;
    _reported = now;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // report the latest value, which may have moved on again in the meantime
      if (listEquals(_reported, _delivered)) return;
      _delivered = _reported;
      widget.onResolved?.call(_reported);
    });
  }
}
