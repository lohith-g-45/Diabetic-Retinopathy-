import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

/// A summary of everything in a database, used to prove that an encrypted copy holds exactly the
/// same data as the original: the version, and for every table its row count and a SHA-256 over its
/// rows. Row order does not matter (each row is hashed on its own, the hashes are sorted).
class DatabaseFingerprint {
  const DatabaseFingerprint({required this.userVersion, required this.tables});

  final int userVersion;

  /// table name -> (row count, content hash)
  final Map<String, TableFingerprint> tables;

  /// Reads the fingerprint of an open database. Includes `sqlite_sequence` (the AUTOINCREMENT
  /// counters, which decide whether a deleted id could be reused) but no other internal table.
  static Future<DatabaseFingerprint> of(Database db) async {
    final userVersion = (await db.rawQuery('PRAGMA user_version')).first.values.first as int;
    final names = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND (name NOT LIKE 'sqlite_%' OR name = 'sqlite_sequence') "
      "AND name NOT LIKE 'android_%' ORDER BY name",
    ))
        .map((r) => r['name'] as String)
        .toList();

    final tables = <String, TableFingerprint>{};
    for (final name in names) {
      final rows = await db.rawQuery('SELECT * FROM "$name"');
      final rowHashes = rows.map((r) => sha256.convert(utf8.encode(jsonEncode(_canonical(r)))).toString()).toList()..sort();
      tables[name] = TableFingerprint(rows.length, sha256.convert(utf8.encode(rowHashes.join(','))).toString());
    }
    return DatabaseFingerprint(userVersion: userVersion, tables: tables);
  }

  /// Column order does not depend on the file, but sort anyway so the hash cannot be fooled by it.
  static Map<String, Object?> _canonical(Map<String, Object?> row) {
    final keys = row.keys.toList()..sort();
    return {for (final k in keys) k: row[k]};
  }

  /// A list of plain-language differences, empty if the two are identical.
  List<String> differencesFrom(DatabaseFingerprint other) {
    final out = <String>[];
    if (userVersion != other.userVersion) out.add('user_version $userVersion vs ${other.userVersion}');
    for (final name in {...tables.keys, ...other.tables.keys}) {
      final a = tables[name], b = other.tables[name];
      if (a == null || b == null) {
        out.add('table $name exists in only one of them');
      } else if (a.rowCount != b.rowCount) {
        out.add('table $name row count ${a.rowCount} vs ${b.rowCount}');
      } else if (a.contentHash != b.contentHash) {
        out.add('table $name content differs');
      }
    }
    return out;
  }
}

class TableFingerprint {
  const TableFingerprint(this.rowCount, this.contentHash);

  final int rowCount;
  final String contentHash;

  @override
  String toString() => '$rowCount rows, ${contentHash.substring(0, 12)}...';
}
