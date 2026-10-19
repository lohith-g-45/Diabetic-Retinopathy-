import 'package:flutter/material.dart';

import '../config/online_config.dart';
import '../services/dr_inference_service.dart';

/// What the app is, what it is not, which models it uses, and what has (and has not)
/// been measured. Model names are read from the code that uses them, not typed twice.
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  /// Shown first, in bold. Kept as constants so tests and docs can quote them.
  static const String disclaimerTitle = 'A screening aid, not a diagnosis';
  static const String disclaimer =
      'DR Screen is a screening aid for doctors. It looks at a retina photograph and '
      'estimates whether diabetic retinopathy may need referral. It is not a diagnosis, '
      'it is not a medical device, and it has not been clinically validated. Every result '
      'must be confirmed by a qualified doctor.';

  /// Where the figures below were measured. Source: docs/offline_preprocessing_notes.md
  /// (on-device model, run on the phone, compared with the original labels).
  static const String accuracyIntro =
      'Measured on APTOS retina images (a public dataset) - NOT on photographs taken with '
      "this device's camera, and NOT on your patients.";
  static const List<String> accuracyLines = [
    'On-device model, 100 APTOS validation images (50 labelled DR and 50 labelled no DR in the dataset, '
        'mostly moderate disease): accuracy 95.0%, sensitivity 94.0% (47 of 50), specificity 96.0% (48 of 50).',
    'On-device model, 40 other APTOS images (20 DR, 20 no DR): accuracy 97.5%, sensitivity 100% (20 of 20), '
        'specificity 95.0% (19 of 20).',
    'These samples are small. They say very little about Severe and Proliferative disease, and they are not '
        'a clinical validation.',
    'No accuracy figure has been measured by this project for the online model.',
    'The uncertain-result warning uses thresholds that were chosen by judgement and are unvalidated.',
  ];

  static const String lightModeNote = 'The app is designed for light mode.';

  static const String dataNote =
      'Patient records and photographs are stored on this phone. A photograph is only sent to a server when the '
      'doctor has switched on online detailed grading in Settings and the patient has given consent. '
      'If the doctor also switches on "Share de-identified results", a copy of each result of a patient who '
      'agreed to it is sent to a study server: no name, phone number or photograph, the age as a range and '
      'only the month of the visit.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant);

    Widget section(String title, List<Widget> children) => Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              ...children,
            ],
          ),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('About and disclaimer')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          section(disclaimerTitle, [
            Text(disclaimer, key: const Key('about-disclaimer')),
          ]),
          section('Models', [
            Text(
              'On-device screening (works offline): ${DrInferenceService.modelVersion}. '
              'Two outcomes: No DR or Referable DR.',
              key: const Key('about-offline-model'),
            ),
            const SizedBox(height: 8),
            Text(
              'Online detailed grading (needs internet and consent): ${OnlineConfig.expectedModelVersion}. '
              'Five grades: No DR, Mild, Moderate, Severe, Proliferative. Severe and Proliferative are the '
              'least reliable grades.',
              key: const Key('about-online-model'),
            ),
          ]),
          section('How well does it work?', [
            Text(accuracyIntro, key: const Key('about-accuracy-intro'), style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (final line in accuracyLines) ...[
              Text(line, style: muted),
              const SizedBox(height: 6),
            ],
          ]),
          section('Your data', [Text(dataNote, key: const Key('about-data'))]),
          section('Display', [Text(lightModeNote, key: const Key('about-light-mode'))]),
        ],
      ),
    );
  }
}
