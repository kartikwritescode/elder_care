import 'package:elder_care/app/utils/app_snackbar.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/crash_reporter.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/chat/views/chat_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
    try {
      await Supabase.initialize(
        url: 'https://fake-bug09-test.supabase.co',
        anonKey: 'fake-anon-key',
        debug: false,
        authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
      );
    } catch (_) {
      // Already initialized in shared test process.
    }
  });

  tearDown(() {
    Get.reset();
  });

  group('AppSnackbar safe feedback helper (BUG-09)', () {
    test('never throws when called without an Overlay or ScaffoldMessenger', () {
      expect(
        () => AppSnackbar.show('SOS Request Sent', 'Alert sent to caregiver.'),
        returnsNormally,
      );
    });

    testWidgets('shows visible floating SnackBar via ScaffoldMessenger.maybeOf(context)',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => AppSnackbar.show(
                  'Sharing Paused',
                  'Location sharing is paused.',
                  context: context,
                ),
                child: const Text('Pause'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Pause'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Sharing Paused'), findsOneWidget);
      expect(find.text('Location sharing is paused.'), findsOneWidget);
    });

    testWidgets('shows SnackBar via messengerKey inside GetMaterialApp without uncaught error',
        (tester) async {
      await tester.pumpWidget(
        GetMaterialApp(
          scaffoldMessengerKey: AppSnackbar.messengerKey,
          home: Scaffold(
            body: ElevatedButton(
              onPressed: () => AppSnackbar.show(
                'SOS Request Sent',
                'Alert sent to caregiver(s).',
                backgroundColor: Colors.red.shade600,
                colorText: Colors.white,
              ),
              child: const Text('SOS'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('SOS'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('SOS Request Sent'), findsOneWidget);
      expect(find.text('Alert sent to caregiver(s).'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('selects contrasting dark text on white background',
        (tester) async {
      await tester.pumpWidget(
        GetMaterialApp(
          scaffoldMessengerKey: AppSnackbar.messengerKey,
          home: Scaffold(
            body: ElevatedButton(
              onPressed: () => AppSnackbar.show(
                'Success',
                'Profile image updated!',
                backgroundColor: Colors.white,
              ),
              child: const Text('Save'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final titleWidget = tester.widget<Text>(find.text('Success'));
      expect(titleWidget.style?.color, const Color(0xFF1A1A1A));
    });
  });

  group('CrashReporter diagnostics (BUG-09)', () {
    test('preserves error message and stack trace in debug mode with PII scrubbed', () {
      String? logged;
      final error = FlutterError('No Overlay widget found for alice@example.com');
      final stack = StackTrace.current;

      CrashReporter.handlePlatformError(
        error,
        stack,
        isRelease: false,
        debugReporter: (msg) => logged = msg,
      );

      expect(logged, isNotNull);
      expect(logged, contains('FlutterError'));
      expect(logged, contains('No Overlay widget found'));
      expect(logged, contains('[REDACTED_EMAIL]'));
      expect(logged!.contains('alice@example.com'), isFalse);
      expect(logged, contains('#0'));
    });

    test('forwards errors to release reporter instead of debug logger in release mode', () {
      Object? reportedError;
      StackTrace? reportedStack;
      String? debugLogged;
      final error = StateError('boom');
      final stack = StackTrace.current;

      CrashReporter.handlePlatformError(
        error,
        stack,
        isRelease: true,
        releaseReporter: (e, s) {
          reportedError = e;
          reportedStack = s;
        },
        debugReporter: (msg) => debugLogged = msg,
      );

      expect(reportedError, same(error));
      expect(reportedStack, same(stack));
      expect(debugLogged, isNull);
    });
  });

  group('OAuth PKCE deep-link error guard (BUG-21)', () {
    test('friendlyAuthStreamError translates PKCE code verifier error clearly', () {
      const error = AuthException(
        'Code verifier could not be found in local storage.',
      );
      final msg = AuthController.friendlyAuthStreamError(error);
      expect(msg.toLowerCase(), contains('another copy of eldercare'));
      expect(msg.toLowerCase(), contains('try signing in again'));
    });

    testWidgets('handleAuthStreamError resets loading and displays friendly snackbar',
        (tester) async {
      final auth = AuthController(autoInitListener: false);
      Get.put<AuthController>(auth);
      auth.isLoading.value = true;

      await tester.pumpWidget(
        GetMaterialApp(
          scaffoldMessengerKey: AppSnackbar.messengerKey,
          home: const Scaffold(body: Text('Login')),
        ),
      );

      auth.handleAuthStreamError(
        const AuthException('Code verifier could not be found in local storage.'),
        StackTrace.current,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(auth.isLoading.value, isFalse);
      expect(find.text('Sign-In Error'), findsOneWidget);
      expect(
        find.textContaining('another copy of ElderCare'),
        findsOneWidget,
      );
    });
  });

  group('ChatScreen Call contact feedback (BUG-09)', () {
    Widget buildChatApp({
      String? partnerPhone,
      Future<bool> Function(String phone)? callContact,
    }) {
      final auth = AuthController(autoInitListener: false);
      Get.put<AuthController>(auth);
      return GetMaterialApp(
        scaffoldMessengerKey: AppSnackbar.messengerKey,
        home: ChatScreen(
          chatId: 'test-chat-bug09',
          partnerId: 'partner-1',
          partnerName: 'Test Caregiver',
          partnerPhone: partnerPhone,
          keyboardInset: 0,
          callContact: callContact,
        ),
      );
    }

    testWidgets('shows Call Unavailable when partnerPhone is empty', (tester) async {
      await tester.pumpWidget(buildChatApp(partnerPhone: ''));
      await tester.pump();

      await tester.tap(find.byTooltip('Call contact'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Call Unavailable'), findsOneWidget);
      expect(find.text('No phone number linked for this contact.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows Call Unavailable when makePhoneCall returns false',
        (tester) async {
      String? calledWith;
      await tester.pumpWidget(
        buildChatApp(
          partnerPhone: '+919876543210',
          callContact: (phone) async {
            calledWith = phone;
            return false;
          },
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Call contact'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(calledWith, '+919876543210');
      expect(find.text('Call Unavailable'), findsOneWidget);
      expect(
        find.text('Could not open the phone dialer for this contact.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not show error snackbar when makePhoneCall succeeds',
        (tester) async {
      String? calledWith;
      await tester.pumpWidget(
        buildChatApp(
          partnerPhone: '+919876543210',
          callContact: (phone) async {
            calledWith = phone;
            return true;
          },
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Call contact'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(calledWith, '+919876543210');
      expect(find.text('Call Unavailable'), findsNothing);
    });
  });
}
