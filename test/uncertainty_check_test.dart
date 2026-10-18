import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/services/uncertainty_check.dart';

const _no = 'No DR';
const _ref = 'Referable DR';

UncertaintyResult _assess(String label, double confidence, [List<double>? online]) =>
    assessUncertainty(offlineLabel: label, offlineConfidence: confidence, onlineProbabilities: online);

void main() {
  group('the cases from the brief', () {
    test('screenshot: offline No DR 97.4% vs online [39.4, 9.8, 30.6, 12.4, 7.8]', () {
      final r = _assess(_no, 0.974, [0.394, 0.098, 0.306, 0.124, 0.078]);
      expect(r.reasons, [UncertaintyReason.disagreement, UncertaintyReason.onlineLowConfidence]);
      expect(r.severity, UncertaintySeverity.uncertain);
      expect(r.isUncertain, isTrue);
    });

    test('agreeing and confident: offline 0.02 (No DR 98%) vs online No DR 90%', () {
      final r = _assess(_no, 0.98, [0.9, 0.05, 0.03, 0.01, 0.01]);
      expect(r.reasons, isEmpty);
      expect(r.severity, UncertaintySeverity.none);
      expect(r.isUncertain, isFalse);
    });

    test('offline referable 0.95 vs online No DR 0.8: disagreement only', () {
      final r = _assess(_ref, 0.95, [0.8, 0.1, 0.05, 0.03, 0.02]);
      expect(r.reasons, [UncertaintyReason.disagreement]);
    });

    test('offline 0.55 (referable, borderline) with no online result: borderline only', () {
      final r = _assess(_ref, 0.55);
      expect(r.reasons, [UncertaintyReason.offlineBorderline]);
    });

    test('no online result and a confident offline result: nothing', () {
      expect(_assess(_no, 0.97).reasons, isEmpty);
      expect(_assess(_ref, 0.93).reasons, isEmpty);
    });
  });

  group('boundaries', () {
    test('offline confidence: exactly 0.70 is not borderline, just below is', () {
      expect(_assess(_no, 0.70).reasons, isEmpty);
      expect(_assess(_ref, 0.70).reasons, isEmpty);
      expect(_assess(_no, 0.6999).reasons, [UncertaintyReason.offlineBorderline]);
      expect(_assess(_ref, 0.6999).reasons, [UncertaintyReason.offlineBorderline]);
    });

    test('online top class exactly 0.50 gives no low-confidence reason', () {
      final r = _assess(_no, 0.9, [0.1, 0.5, 0.2, 0.1, 0.1]);
      expect(r.has(UncertaintyReason.onlineLowConfidence), isFalse);
      final below = _assess(_no, 0.9, [0.1, 0.4999, 0.2, 0.1, 0.1001]);
      expect(below.has(UncertaintyReason.onlineLowConfidence), isTrue);
    });

    test('online any-DR boundary: P(any DR) exactly 0.50 counts as "online says DR"', () {
      // P(No DR) = 0.5, P(any DR) = 0.5
      final withNoDr = _assess(_no, 0.9, [0.5, 0.25, 0.15, 0.05, 0.05]);
      expect(withNoDr.has(UncertaintyReason.disagreement), isTrue, reason: 'offline No DR vs online DR');
      final withRef = _assess(_ref, 0.9, [0.5, 0.25, 0.15, 0.05, 0.05]);
      expect(withRef.has(UncertaintyReason.disagreement), isFalse, reason: 'both say DR');
      // just above 0.5 for No DR: online says No DR
      expect(_assess(_no, 0.9, [0.5001, 0.25, 0.15, 0.05, 0.0499]).has(UncertaintyReason.disagreement), isFalse);
    });
  });

  group('agreement with DrInferenceService (raw > 0.5 means Referable)', () {
    // DrInferenceService: isReferable = raw > 0.5; confidence = isReferable ? raw : 1 - raw
    ({String label, double confidence}) stored(double raw) {
      final referable = raw > kOfflineReferableThreshold;
      return (label: referable ? _ref : _no, confidence: referable ? raw : 1.0 - raw);
    }

    test('the threshold constant is the service\'s 0.5', () {
      expect(kOfflineReferableThreshold, 0.5);
    });

    test('label "No DR" at confidence exactly 0.5 is raw p = 0.5, which is NOT referable', () {
      const label = _no;
      const confidence = 0.5;
      final p = offlineReferableProbability(label, confidence);
      expect(p, 0.5);
      expect(p > kOfflineReferableThreshold, isFalse, reason: 'raw 0.5 is "No DR" under raw > 0.5');
      // and the check treats it as the No DR side, with a borderline warning
      expect(_assess(label, confidence, [0.9, 0.05, 0.03, 0.01, 0.01]).reasons, [UncertaintyReason.offlineBorderline]);
      expect(_assess(label, confidence, [0.1, 0.4, 0.3, 0.1, 0.1]).reasons, contains(UncertaintyReason.disagreement));
    });

    test('recovered p equals the raw output for a range of raw values, and the side matches the label', () {
      for (final raw in [0.0, 0.026, 0.3, 0.4999, 0.5, 0.5001, 0.55, 0.95, 1.0]) {
        final s = stored(raw);
        final p = offlineReferableProbability(s.label, s.confidence);
        expect(p, closeTo(raw, 1e-12), reason: 'raw $raw');
        expect(p > kOfflineReferableThreshold, s.label == _ref, reason: 'raw $raw');
      }
    });
  });

  // Replaces the two tests of the removed "Results differ" rule that lived in
  // online_grading_card_test.dart (group 'results differ'). The old rule compared
  // the online TOP CLASS with the offline label; the banner uses P(any DR) >= 0.5.
  // For every scenario those tests covered (a confidently peaked online result)
  // the two rules give the same answer.
  group('banner disagreement covers the removed "Results differ" scenarios', () {
    // online results whose top class is the named grade, peaked at >= 60%
    const peaked = <String, List<double>>{
      'No DR': [0.70, 0.10, 0.10, 0.05, 0.05],
      'Mild': [0.10, 0.60, 0.10, 0.10, 0.10],
      'Moderate': [0.05, 0.10, 0.60, 0.15, 0.10],
      'Severe': [0.05, 0.10, 0.10, 0.65, 0.10],
      'Proliferative': [0.05, 0.10, 0.10, 0.10, 0.65],
    };
    bool disagrees(String offlineLabel, String grade) =>
        _assess(offlineLabel, 0.9, peaked[grade]).has(UncertaintyReason.disagreement);

    test('one says no DR and the other says any grade -> disagreement', () {
      for (final grade in ['Mild', 'Moderate', 'Severe', 'Proliferative']) {
        expect(disagrees(_no, grade), isTrue, reason: 'offline No DR vs $grade');
      }
      expect(disagrees(_ref, 'No DR'), isTrue);
    });

    test('both say no DR, or both say there is DR -> no disagreement', () {
      expect(disagrees(_no, 'No DR'), isFalse);
      for (final grade in ['Mild', 'Moderate', 'Severe', 'Proliferative']) {
        expect(disagrees(_ref, grade), isFalse, reason: 'offline Referable vs $grade');
      }
    });
  });

  group('robustness', () {
    test('a wrong-length or non-finite online list is treated as no online result', () {
      expect(_assess(_no, 0.97, [0.9, 0.1]).reasons, isEmpty);
      expect(_assess(_no, 0.97, const [double.nan, 0.1, 0.1, 0.1, 0.1]).reasons, isEmpty);
      expect(_assess(_no, 0.97, const []).reasons, isEmpty);
    });

    test('reasons come in a fixed order, and all three can apply together', () {
      final r = _assess(_ref, 0.6, [0.45, 0.2, 0.15, 0.1, 0.1]);
      expect(r.reasons, [UncertaintyReason.onlineLowConfidence, UncertaintyReason.offlineBorderline],
          reason: 'offline DR vs online P(any DR) = 0.55 agree; top 0.45 is low; offline 0.6 is borderline');
      final all = _assess(_no, 0.6, [0.4, 0.3, 0.2, 0.05, 0.05]);
      expect(all.reasons, [
        UncertaintyReason.disagreement,
        UncertaintyReason.onlineLowConfidence,
        UncertaintyReason.offlineBorderline,
      ]);
    });
  });
}
