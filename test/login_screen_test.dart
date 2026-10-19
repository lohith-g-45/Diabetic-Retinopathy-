import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dr_screening_app/screens/login_screen.dart';
import 'package:dr_screening_app/theme/app_theme.dart';
import 'package:dr_screening_app/utils/app_log.dart';

void main() {
  late List<String> logged;

  setUp(() {
    logged = [];
    AppLog.sink = logged.add;
  });

  tearDown(() => AppLog.sink = (line) {});

  Future<void> show(WidgetTester tester, {Future<void> Function(String, String)? signIn}) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: AppTheme.light, home: LoginScreen(signIn: signIn)));
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.enterText(find.widgetWithText(TextFormField, 'Email'), 'doctor@example.com');
    await tester.enterText(find.widgetWithText(TextFormField, 'Password'), 'not-a-real-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign In'));
    await tester.pump();
    await tester.pump();
  }

  const expected = {
    'invalid-email': 'That email address looks invalid.',
    'user-disabled': 'This account has been disabled.',
    'user-not-found': 'No account found with that email.',
    'wrong-password': 'Incorrect email or password.',
    'invalid-credential': 'Incorrect email or password.',
    'weak-password': 'Password must be at least 6 characters.',
    'network-request-failed': 'Could not reach the sign-in service. Check the internet connection and try again.',
    'too-many-requests': 'Too many attempts. Please wait a few minutes and try again.',
    // an unknown code must NOT be shown to the user
    'some-brand-new-firebase-code': 'Could not sign in. Please try again.',
  };

  for (final entry in expected.entries) {
    testWidgets('sign-in error "${entry.key}" shows plain words, never the code', (tester) async {
      await show(tester, signIn: (e, p) async => throw FirebaseAuthException(code: entry.key, message: 'The raw library message with details.'));

      await submit(tester);

      expect(find.text(entry.value), findsOneWidget);
      expect(find.textContaining(entry.key == 'some-brand-new-firebase-code' ? 'brand-new' : '/'), findsNothing);
      expect(find.textContaining('raw library message'), findsNothing);
      expect(find.textContaining('FirebaseAuthException'), findsNothing);
      expect(tester.widget<FilledButton>(find.byType(FilledButton).first).onPressed, isNotNull, reason: 'the button works again');
    });
  }

  testWidgets('an unexpected error (not a Firebase one) is a plain message too, and is logged', (tester) async {
    await show(tester, signIn: (e, p) async => throw StateError('socket closed at /data/secret'));

    await submit(tester);

    expect(find.text('Something went wrong. Please try again.'), findsOneWidget);
    expect(find.textContaining('socket'), findsNothing);
    expect(find.textContaining('/data'), findsNothing);
    expect(logged.join('\n'), contains('sign in (unexpected)'));
  });

  testWidgets('empty fields are caught before anything is sent', (tester) async {
    var calls = 0;
    await show(tester, signIn: (e, p) async => calls++);

    await tester.tap(find.widgetWithText(FilledButton, 'Sign In'));
    await tester.pump();

    expect(find.text('Enter your email'), findsOneWidget);
    expect(find.text('Enter your password'), findsOneWidget);
    expect(calls, 0);
  });

  testWidgets('leaving the screen while a sign-in is still running does not crash', (tester) async {
    await show(tester, signIn: (e, p) async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      throw FirebaseAuthException(code: 'network-request-failed');
    });

    await submit(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox())); // the screen is gone
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
  });
}
