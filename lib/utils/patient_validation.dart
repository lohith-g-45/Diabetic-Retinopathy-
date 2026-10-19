/// Validation of the patient form, as pure functions (each returns an error message or null).
/// The rules are deliberately simple and forgiving: they stop typing mistakes, not unusual names.
library;

const int kMinAge = 1;
const int kMaxAge = 120;
const int kMinPhoneDigits = 7;
const int kMaxPhoneDigits = 15; // the international maximum (E.164)
const int kMinNameLength = 2;
const int kMaxNameLength = 100;

String? validatePatientName(String? value) {
  final name = (value ?? '').trim();
  if (name.isEmpty) return 'Enter patient name';
  if (name.length < kMinNameLength) return 'The name is too short';
  if (name.length > kMaxNameLength) return 'The name is too long ($kMaxNameLength characters at most)';
  return null;
}

String? validatePatientAge(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return 'Enter the age';
  final age = int.tryParse(text);
  if (age == null || age < kMinAge || age > kMaxAge) return 'Enter an age between $kMinAge and $kMaxAge';
  return null;
}

/// Digits, spaces and the usual + - ( ) . are allowed; what counts is the number of digits.
String? validatePatientPhone(String? value) {
  final text = (value ?? '').trim();
  if (text.isEmpty) return 'Enter phone number';
  if (RegExp(r'[^0-9+\-\s().]').hasMatch(text)) return 'The phone number may only contain digits, spaces and + - ( )';
  final digits = text.replaceAll(RegExp(r'[^0-9]'), '').length;
  if (digits < kMinPhoneDigits || digits > kMaxPhoneDigits) {
    return 'Enter a valid phone number ($kMinPhoneDigits to $kMaxPhoneDigits digits)';
  }
  return null;
}
