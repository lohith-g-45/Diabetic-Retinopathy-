import 'package:flutter/material.dart';

/// A plain "this could not be loaded" message with a Try again button. [message] must be fixed,
/// human-written text - never an exception message or a path.
class ErrorRetryView extends StatelessWidget {
  const ErrorRetryView({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      key: const Key('error-retry-view'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: Theme.of(context).colorScheme.error),
            const SizedBox(height: 12),
            Text(message, key: const Key('error-retry-message'), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(key: const Key('error-retry-button'), onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}
