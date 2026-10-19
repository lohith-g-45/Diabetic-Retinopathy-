import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the release configuration so it cannot drift: shrinking is on, signing reads a git-ignored file with a
/// loud fallback, no secret is written into the repository, and the application id is untouched.
void main() {
  final gradle = File('android/app/build.gradle.kts').readAsStringSync();
  final rules = File('android/app/proguard-rules.pro').readAsStringSync();

  group('signing', () {
    test('reads android/key.properties; passwords come from the file, never from the build script', () {
      expect(gradle, contains('rootProject.file("key.properties")'));
      for (final key in ['storeFile', 'storePassword', 'keyAlias', 'keyPassword']) {
        expect(gradle, contains('"$key"'), reason: key);
      }
      // a password written into the script would be assigned a quoted text; reading it from the file is not
      expect(RegExp(r'(storePassword|keyPassword)\s*=\s*"[^"]').hasMatch(gradle), isFalse);
      expect(gradle, contains('keystoreProperties.getProperty("storePassword")'));
    });

    test('without the file the release build falls back to the debug key AND says so loudly', () {
      expect(gradle, contains('signingConfigs.getByName("debug")'));
      expect(gradle, contains('WARNING: this RELEASE build is signed with the DEBUG key'));
      expect(gradle, contains('NOT suitable for distribution'));
      // `flutter build` hides ordinary Gradle log lines; stderr is shown (checked by building without a key.properties)
      expect(gradle, contains('System.err.println('));
      expect(gradle, isNot(contains('logger.warn(')));
    });

    test('with the file, the release build uses its own signing config', () {
      expect(gradle, contains('create("release")'));
      expect(gradle, contains('signingConfigs.getByName("release")'));
    });

    test('the application id is unchanged (renaming is a separate, user-driven step)', () {
      expect(gradle, contains('applicationId = "io.github.lohithg45.drscreening"'));
      expect(gradle, contains('namespace = "io.github.lohithg45.drscreening"'));
    });
  });

  group('shrinking (R8)', () {
    test('code and resources are shrunk in the release build, with the project rules file', () {
      expect(gradle, contains('isMinifyEnabled = true'));
      expect(gradle, contains('isShrinkResources = true'));
      expect(gradle, contains('getDefaultProguardFile("proguard-android-optimize.txt")'));
      expect(gradle, contains('"proguard-rules.pro"'));
    });

    test('the rules keep what the native/reflective libraries need', () {
      expect(rules, contains('-keep class org.tensorflow.lite.** { *; }'));
      expect(rules, contains('-keep class net.zetetic.database.** { *; }'));
      expect(rules, contains('-keep class com.davidmartos96.sqflite_sqlcipher.** { *; }'));
      expect(rules, contains('-keep class com.it_nomads.fluttersecurestorage.** { *; }'));
      expect(rules, contains('-dontwarn org.tensorflow.lite.gpu.**'));
    });

    test('the rules do not switch shrinking off with a blanket keep', () {
      expect(RegExp(r'-keep class \*\*\s*\{').hasMatch(rules), isFalse);
      expect(rules, isNot(contains('-dontshrink')));
      expect(rules, isNot(contains('-dontobfuscate')));
      expect(rules, isNot(contains('-keep class ** ')));
    });

    test('the GPU delegate stays excluded, as before', () {
      expect(gradle, contains('exclude(group = "org.tensorflow", module = "tensorflow-lite-gpu")'));
      expect(gradle, contains('exclude(group = "org.tensorflow", module = "tensorflow-lite-api")'));
    });
  });

  group('no keystore and no passwords in the repository', () {
    Future<ProcessResult?> git(List<String> args) async {
      try {
        return await Process.run('git', args);
      } on ProcessException {
        return null; // git not installed: skip
      }
    }

    test('every keystore-like path is ignored by git', () async {
      for (final path in [
        'android/key.properties',
        'key.properties',
        'android/app/key.properties',
        'release.jks',
        'android/app/upload-keystore.jks',
        'my.keystore',
        'secrets/store.p12',
        'secrets/store.pfx',
      ]) {
        final r = await git(['check-ignore', '-q', path]);
        if (r == null) return;
        expect(r.exitCode, 0, reason: '$path must be ignored');
      }
    });

    test('the project files are not ignored by mistake', () async {
      for (final path in ['android/app/proguard-rules.pro', 'android/app/build.gradle.kts', 'lib/main.dart']) {
        final r = await git(['check-ignore', '-q', path]);
        if (r == null) return;
        expect(r.exitCode, 1, reason: '$path must not be ignored');
      }
    });

    test('nothing keystore-like is tracked', () async {
      final r = await git(['ls-files']);
      if (r == null) return;
      final tracked = (r.stdout as String).split('\n').where((f) => RegExp(r'(^|/)key\.properties$|\.(jks|keystore|p12|pfx)$').hasMatch(f.trim())).toList();
      expect(tracked, isEmpty, reason: tracked.join('\n'));
    });
  });
}
