import 'dart:async';
import 'dart:io';

import 'package:elder_care/app/utils/app_snackbar.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/profile/controllers/help_support_controller.dart';
import 'package:elder_care/modules/profile/views/help_support_screen.dart';
import 'package:elder_care/modules/profile/views/policies_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    Get.testMode = true;
  });

  tearDown(() {
    Get.reset();
  });

  group('BUG-P04-02 — Transient auth stream error suppression', () {
    test('classifies retryable 504/network/timeout errors as transient', () {
      expect(
        AuthController.isTransientAuthStreamError(
          AuthRetryableFetchException(
            message: 'upstream request timeout',
            statusCode: '504',
          ),
        ),
        isTrue,
      );
      expect(
        AuthController.isTransientAuthStreamError(
          const SocketException('Failed host lookup'),
        ),
        isTrue,
      );
      expect(
        AuthController.isTransientAuthStreamError(
          TimeoutException('Request timed out'),
        ),
        isTrue,
      );
    });

    test('does not classify PKCE or auth credential errors as transient', () {
      expect(
        AuthController.isTransientAuthStreamError(
          const AuthException('Code verifier could not be found in local storage.'),
        ),
        isFalse,
      );
      expect(
        AuthController.isTransientAuthStreamError(
          const AuthException('Invalid login credentials'),
        ),
        isFalse,
      );
    });

    testWidgets(
      'handleAuthStreamError suppresses Sign-In Error snackbar for background 504',
      (tester) async {
        final auth = Get.put(AuthController(autoInitListener: false));
        await tester.pumpWidget(
          GetMaterialApp(
            scaffoldMessengerKey: AppSnackbar.messengerKey,
            home: const Scaffold(body: Text('Home')),
          ),
        );

        auth.handleAuthStreamError(
          AuthRetryableFetchException(
            message: 'upstream request timeout',
            statusCode: '504',
          ),
          StackTrace.empty,
        );
        await tester.pumpAndSettle();

        expect(find.text('Sign-In Error'), findsNothing);
        expect(auth.isLoading.value, isFalse);
      },
    );

    testWidgets(
      'handleAuthStreamError shows snackbar for PKCE code-verifier error',
      (tester) async {
        final auth = Get.put(AuthController(autoInitListener: false));
        await tester.pumpWidget(
          GetMaterialApp(
            scaffoldMessengerKey: AppSnackbar.messengerKey,
            home: const Scaffold(body: Text('Home')),
          ),
        );

        auth.handleAuthStreamError(
          const AuthException('Code verifier could not be found in local storage.'),
          StackTrace.empty,
        );
        await tester.pump();

        expect(find.text('Sign-In Error'), findsOneWidget);
      },
    );
  });

  group('BUG-P04-03 — Dark status bar icons on light Profile sub-screens', () {
    testWidgets('PoliciesScreen sets dark statusBarIconBrightness', (tester) async {
      await tester.pumpWidget(const GetMaterialApp(home: PoliciesScreen()));
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(
        appBar.systemOverlayStyle?.statusBarIconBrightness,
        Brightness.dark,
      );
    });

    testWidgets('HelpSupportScreen sets dark statusBarIconBrightness', (tester) async {
      Get.put(HelpSupportController());
      await tester.pumpWidget(const GetMaterialApp(home: HelpSupportScreen()));
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(
        appBar.systemOverlayStyle?.statusBarIconBrightness,
        Brightness.dark,
      );
    });
  });

  group('BUG-P04-04 — Help & Support FAQ accuracy', () {
    test('references My Caregivers / Invite Code and omits removed UI paths', () {
      final ctrl = Get.put(HelpSupportController());
      final allText = ctrl.faqs
          .map((f) => '${f.shortAnswer}\n${f.longAnswer}')
          .join('\n');

      expect(allText, contains('My Caregivers'));
      expect(allText, contains('One-Time Invite Code'));
      expect(allText, isNot(contains('Manage Connections')));
      expect(allText, isNot(contains('Profile → Settings → Notifications')));
      expect(allText, isNot(contains('Resend verification')));
    });
  });
}
