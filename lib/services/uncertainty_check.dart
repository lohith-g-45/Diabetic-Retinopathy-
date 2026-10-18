// Display-time check for "the result may not be trustworthy". Pure Dart: no
// Flutter, no TFLite, no database. It only looks at what is already stored
// for a visit and never changes it.
//
// NOTE: every threshold below is an UNVALIDATED HEURISTIC chosen by judgement.
// None of them is clinically calibrated; they have not been tested on real
// rig photos or against clinician grades. Treat the warning as "look again",
// never as a diagnosis, and re-tune them once real data exists.

/// An online result (top class probability) below this is "not confident".
const double kOnlineLowConfidenceBelow = 0.50;

/// Online P(any DR) = 1 - P(No DR); at or above this the online model "says DR".
const double kOnlineAnyDrAtOrAbove = 0.50;

/// An offline confidence below this is "borderline".
const double kOfflineBorderlineBelow = 0.70;

/// The offline label stored for a referable result.
const String kOfflineReferableLabel = 'Referable DR';

/// Must stay equal to `DrInferenceService.threshold` (raw sigmoid > 0.5 means
/// 'Referable DR'). Kept as its own constant on purpose: importing the service
/// would pull TFLite into this file. `uncertainty_check_test.dart` checks the
/// label/confidence round trip against this rule.
const double kOfflineReferableThreshold = 0.5;

/// Number of online classes, in the order No DR, Mild, Moderate, Severe,
/// Proliferative.
const int kOnlineClassCount = 5;

enum UncertaintyReason {
  /// The offline and online "any DR" calls differ.
  disagreement,

  /// The online model's best class has a probability below
  /// [kOnlineLowConfidenceBelow].
  onlineLowConfidence,

  /// The offline confidence is below [kOfflineBorderlineBelow].
  offlineBorderline,
}

enum UncertaintySeverity {
  /// No reason applies; show nothing.
  none,

  /// At least one reason applies; show the warning banner.
  uncertain,
}

class UncertaintyResult {
  UncertaintyResult(this.reasons)
      : severity = reasons.isEmpty ? UncertaintySeverity.none : UncertaintySeverity.uncertain;

  /// In a fixed order: disagreement, onlineLowConfidence, offlineBorderline.
  final List<UncertaintyReason> reasons;
  final UncertaintySeverity severity;

  bool get isUncertain => severity == UncertaintySeverity.uncertain;
  bool has(UncertaintyReason reason) => reasons.contains(reason);
}

/// The raw offline P(Referable DR) recovered from what is stored: the label
/// and the confidence in that label. 'Referable DR' -> p = confidence,
/// anything else -> p = 1 - confidence.
double offlineReferableProbability(String offlineLabel, double offlineConfidence) =>
    offlineLabel == kOfflineReferableLabel ? offlineConfidence : 1.0 - offlineConfidence;

/// [offlineLabel] and [offlineConfidence] are the stored offline result.
/// [onlineProbabilities] is the optional online result, five values in the
/// order No DR, Mild, Moderate, Severe, Proliferative. A list of any other
/// length, or with a non-finite value, is treated as "no online result".
UncertaintyResult assessUncertainty({
  required String offlineLabel,
  required double offlineConfidence,
  List<double>? onlineProbabilities,
}) {
  final reasons = <UncertaintyReason>[];

  final online = _validOnline(onlineProbabilities);
  if (online != null) {
    // The label is what the doctor sees on the offline card, so it decides
    // which side the offline result is on; for every stored result it agrees
    // with `offlineReferableProbability(...) > kOfflineReferableThreshold`.
    final offlineSaysDr = offlineLabel == kOfflineReferableLabel;
    final onlineSaysDr = (1.0 - online[0]) >= kOnlineAnyDrAtOrAbove;
    if (offlineSaysDr != onlineSaysDr) reasons.add(UncertaintyReason.disagreement);

    final top = online.reduce((a, b) => a > b ? a : b);
    if (top < kOnlineLowConfidenceBelow) reasons.add(UncertaintyReason.onlineLowConfidence);
  }

  // max(p, 1 - p) written in terms of the stored confidence, which avoids a
  // 1 - (1 - c) rounding step right at the 0.70 boundary.
  final offlineTop = offlineConfidence > 1.0 - offlineConfidence ? offlineConfidence : 1.0 - offlineConfidence;
  if (offlineTop < kOfflineBorderlineBelow) reasons.add(UncertaintyReason.offlineBorderline);

  return UncertaintyResult(List.unmodifiable(reasons));
}

List<double>? _validOnline(List<double>? values) {
  if (values == null || values.length != kOnlineClassCount) return null;
  if (values.any((v) => !v.isFinite)) return null;
  return values;
}
