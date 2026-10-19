import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import 'firebase_options.dart';
import 'screens/splash_screen.dart';
import 'services/cache_sweeper.dart';
import 'services/sync_service.dart';
import 'theme/app_theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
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
