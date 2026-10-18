import 'package:flutter/material.dart';

import '../consent/consent_text.dart';

/// The consent text exactly as defined in consent_text.dart (title, paragraphs,
/// version). Shown to the patient in the new-patient form and on the consent screen.
class ConsentTextView extends StatelessWidget {
  const ConsentTextView({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      key: const Key('consent-text'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(kConsentTitle, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        for (final paragraph in kConsentParagraphs) ...[
          Text(paragraph),
          const SizedBox(height: 12),
        ],
        Text(
          'Consent text version $kConsentVersion',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}
