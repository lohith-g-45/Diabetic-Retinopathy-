import 'package:intl/intl.dart';

/// Formats an ISO-8601 date/datetime string (as stored in the database)
/// into a human-readable form, e.g. "26 Aug 2026". Screens should always
/// go through this rather than displaying a raw ISO string.
String formatDisplayDate(String isoDate) {
  final parsed = DateTime.tryParse(isoDate);
  if (parsed == null) return isoDate; // fall back rather than crash on bad data
  return DateFormat('d MMM yyyy').format(parsed);
}
