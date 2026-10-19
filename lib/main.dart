import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'db/encryption_migrator.dart' show EncryptionStatus;
import 'db/encryption_service.dart';
import 'firebase_options.dart';
import 'screens/database_problem_screen.dart';
import 'screens/splash_screen.dart';
import 'services/cache_sweeper.dart';
import 'services/sync_service.dart';
import 'theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await _start();
}

/// Opens (and if needed encrypts) the patient database BEFORE the app runs. If an encrypted database exists
/// but cannot be unlocked, the app does not start: a plain screen explains it and offers "Try again".
Future<void> _start() async {
  final plan = await EncryptionService.instance.initialize();
  if (plan.status == EncryptionStatus.blocked) {
    runApp(DatabaseProblemApp(message: EncryptionService.blockedMessage(plan.reason), onRetry: _start));
    return;
  }
  // Patient photos that image_picker left in the cache during an earlier run.
  unawaited(CacheSweeper.instance.sweep());
  // Sharing is off by default; if the doctor switched it on, send what is waiting (never blocks start-up).
  unawaited(SyncService.instance.run());
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DR Screen',
      theme: AppTheme.light,
      home: const SplashScreen(),
    );
  }
}
