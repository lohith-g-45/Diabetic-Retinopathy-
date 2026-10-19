import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The app asks for the least it can: the internet and the camera. Everything else is either not declared or
/// explicitly stripped (some libraries make Android add legacy permissions on their own).
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  final declared = <String, bool>{}; // permission -> removed?
  for (final m in RegExp(r'<uses-permission\s+([^>]*?)/>').allMatches(manifest)) {
    final attrs = m.group(1)!;
    final name = RegExp(r'android:name="android\.permission\.([A-Z_]+)"').firstMatch(attrs)?.group(1);
    if (name == null) continue;
    declared[name] = attrs.contains('tools:node="remove"');
  }

  test('what the app really uses is declared', () {
    expect(declared.entries.where((e) => !e.value).map((e) => e.key).toSet(), {'INTERNET', 'CAMERA'});
  });

  test('the storage / phone permissions are stripped, not just absent (so a library cannot add them back)', () {
    for (final name in ['READ_MEDIA_IMAGES', 'READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'READ_PHONE_STATE']) {
      expect(declared[name], isTrue, reason: '$name must carry tools:node="remove"');
    }
    expect(manifest, contains('xmlns:tools="http://schemas.android.com/tools"'));
  });

  test('no other permission is requested anywhere in the manifest', () {
    expect(declared.keys.toSet(), {'INTERNET', 'CAMERA', 'READ_MEDIA_IMAGES', 'READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE', 'READ_PHONE_STATE'});
    expect(RegExp(r'<uses-permission-sdk-23').hasMatch(manifest), isFalse);
  });

  test('the camera is not a hard requirement of the device (a tablet without one can still run the rest)', () {
    expect(manifest, contains('android.hardware.camera" android:required="false"'));
  });

  test('the code never asks for the photo library, storage or phone permissions', () {
    final offenders = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      for (final line in f.readAsLinesSync()) {
        if (line.trimLeft().startsWith('//')) continue;
        if (RegExp(r'Permission\.(photos|storage|phone|manageExternalStorage|mediaLibrary|accessMediaLocation|videos|audio|photosAddOnly)\b').hasMatch(line)) {
          offenders.add('${f.path}: ${line.trim()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
