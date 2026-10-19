import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Shown INSTEAD of the app when the encrypted patient database cannot be opened (its key is missing from
/// this phone's secure storage, or does not fit). Nothing is deleted or replaced, and no new empty database
/// is created. The only action is to try again; there is deliberately no "start fresh" button here.
class DatabaseProblemApp extends StatelessWidget {
  const DatabaseProblemApp({
    super.key,
    required this.message,
    required this.onRetry,
    this.title = 'Patient database locked',
  });

  final String message;
  final Future<void> Function() onRetry;
  final String title;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DR Screen',
      theme: AppTheme.light,
      home: Scaffold(
        body: SafeArea(
          // centred when there is room, scrollable when text is large
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight - 48),
                child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.lock_outline, size: 56),
                const SizedBox(height: 16),
                Text(title, key: const Key('db-problem-title'), style: Theme.of(context).textTheme.headlineSmall, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                Text(message, key: const Key('db-problem-message'), textAlign: TextAlign.center),
                const SizedBox(height: 24),
                FilledButton(key: const Key('db-problem-retry'), onPressed: onRetry, child: const Text('Try again')),
              ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
