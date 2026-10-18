import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the Android backup lock-down: patient data and retina photos must not
/// be copyable by adb or Google backup. (The real proof is the Android build
/// accepting these files; this stops them being edited away by accident.)
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  String attr(String name) {
    final m = RegExp('android:$name="([^"]*)"').firstMatch(manifest);
    expect(m, isNotNull, reason: 'android:$name is missing from the manifest');
    return m!.group(1)!;
  }

  test('the manifest turns backup off and points at the exclusion rules', () {
    expect(attr('allowBackup'), 'false');
    expect(attr('fullBackupContent'), '@xml/backup_rules');
    expect(attr('dataExtractionRules'), '@xml/data_extraction_rules');
  });

  test('both rule files exist and exclude every data domain, with no include', () {
    final fullBackup = File('android/app/src/main/res/xml/backup_rules.xml').readAsStringSync();
    final extraction = File('android/app/src/main/res/xml/data_extraction_rules.xml').readAsStringSync();

    for (final domain in ['root', 'file', 'database', 'sharedpref', 'external']) {
      expect(fullBackup, contains('<exclude domain="$domain" path="." />'), reason: 'backup_rules.xml: $domain');
      expect(extraction, contains('<exclude domain="$domain" path="." />'), reason: 'data_extraction_rules.xml: $domain');
    }
    expect(fullBackup, isNot(contains('<include')));
    expect(extraction, isNot(contains('<include')));
    // both cloud backup and device-to-device transfer are covered
    expect(extraction, contains('<cloud-backup>'));
    expect(extraction, contains('<device-transfer>'));
    // device-protected storage is excluded for cloud backup and transfer alike
    expect(RegExp('domain="device_database"').allMatches(extraction).length, 2);
  });
}
