import 'dart:convert';

import 'package:elder_care/app/utils/app_snackbar.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/care_link_controller.dart';
import 'package:elder_care/modules/profile/controllers/linked_users_controller.dart';
import 'package:elder_care/modules/profile/views/profile_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef _MockHttpHandler = Future<http.Response> Function(http.Request request);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MockHttpHandler mockHandler;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();

    mockHandler = (request) async => http.Response(
          jsonEncode([]),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );

    await Supabase.initialize(
      url: 'https://test.supabase.co',
      anonKey: 'test-anon-key',
      httpClient: MockClient((request) => mockHandler(request)),
    );
  });

  setUp(() async {
    Get.testMode = false;
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
    mockHandler = (request) async => http.Response(
          jsonEncode([]),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
  });

  tearDown(() {
    Get.reset();
    Get.testMode = true;
  });

  Future<void> pumpProfile(WidgetTester tester, UserModel user) async {
    tester.view.physicalSize = const Size(412 * 2, 915 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final auth = Get.put(AuthController(autoInitListener: false));
    auth.user.value = user;

    await tester.pumpWidget(
      GetMaterialApp(
        scaffoldMessengerKey: AppSnackbar.messengerKey,
        home: ProfileScreen(),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('BUG-16 & BUG-19 — ProfileScreen Care ID cleanup & semantics', () {
    testWidgets(
      'Caregiver Profile hides Care ID completely and keeps header semantics separate',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await pumpProfile(
            tester,
            UserModel(
              id: 'cg-1',
              fullName: 'Kartik Kumar',
              email: 'kartik@example.com',
              role: 'caregiver',
              careId: '569906',
            ),
          );

          expect(find.textContaining('Care ID'), findsNothing);
          expect(find.textContaining('569906'), findsNothing);
          expect(find.text('Caregiver'), findsOneWidget);
          expect(find.text('Kartik Kumar'), findsOneWidget);
          expect(find.text('kartik@example.com'), findsOneWidget);

          final avatarNode = tester.getSemantics(
            find.bySemanticsLabel('Edit profile photo'),
          );
          final nameNode = tester.getSemantics(find.text('Kartik Kumar'));
          final emailNode = tester.getSemantics(find.text('kartik@example.com'));
          final roleNode = tester.getSemantics(find.text('Caregiver'));

          expect(avatarNode.getSemanticsData().flagsCollection.isButton, isTrue);
          expect(avatarNode.label, 'Edit profile photo');
          expect(avatarNode.label, isNot(contains('Kartik Kumar')));
          expect(avatarNode.label, isNot(contains('kartik@example.com')));
          expect(avatarNode.label, isNot(contains('Caregiver')));
          expect(avatarNode.label, isNot(contains('569906')));

          // Each header field must be its own distinct semantics node
          expect(avatarNode.id, isNot(equals(nameNode.id)));
          expect(nameNode.id, isNot(equals(emailNode.id)));
          expect(emailNode.id, isNot(equals(roleNode.id)));
          expect(roleNode.id, isNot(equals(avatarNode.id)));
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'Receiver Profile hides legacy 6-digit Care ID and keeps avatar/text semantics unmerged',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await pumpProfile(
            tester,
            UserModel(
              id: 'rx-1',
              fullName: 'Davinder Kaur',
              email: 'davinder@example.com',
              role: 'receiver',
              careId: '879977',
            ),
          );

          expect(find.textContaining('Care ID'), findsNothing);
          expect(find.textContaining('879977'), findsNothing);
          expect(find.text('Receiver'), findsOneWidget);
          expect(find.text('Davinder Kaur'), findsOneWidget);
          expect(find.text('davinder@example.com'), findsOneWidget);

          final avatarNode = tester.getSemantics(
            find.bySemanticsLabel('Edit profile photo'),
          );
          final nameNode = tester.getSemantics(find.text('Davinder Kaur'));
          final emailNode = tester.getSemantics(find.text('davinder@example.com'));
          final roleNode = tester.getSemantics(find.text('Receiver'));

          expect(avatarNode.getSemanticsData().flagsCollection.isButton, isTrue);
          expect(avatarNode.label, 'Edit profile photo');
          expect(avatarNode.label, isNot(contains('Davinder Kaur')));
          expect(avatarNode.label, isNot(contains('davinder@example.com')));
          expect(avatarNode.label, isNot(contains('Receiver')));
          expect(avatarNode.label, isNot(contains('879977')));

          expect(nameNode.getSemanticsData().flagsCollection.isHeader, isTrue);
          expect(avatarNode.id, isNot(equals(nameNode.id)));
          expect(nameNode.id, isNot(equals(emailNode.id)));
          expect(emailNode.id, isNot(equals(roleNode.id)));
          expect(roleNode.id, isNot(equals(avatarNode.id)));
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('showCreateInviteDialog — live 12-char invite code dialog & error handling', () {
    testWidgets('opens One-Time Invite Code dialog on RPC success', (tester) async {
      mockHandler = (request) async {
        if (request.url.path.endsWith('/rpc/create_care_link_invite')) {
          return http.Response(
            jsonEncode([
              {
                'invite_id': 'inv-123',
                'code': 'ABCD2345EFGH',
                'expires_at': DateTime.now()
                    .toUtc()
                    .add(const Duration(minutes: 30))
                    .toIso8601String(),
              }
            ]),
            200,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }
        return http.Response(
          jsonEncode([]),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      };

      final auth = Get.put(AuthController(autoInitListener: false));
      auth.user.value = UserModel(
        id: 'rx-1',
        fullName: 'Davinder Kaur',
        role: 'receiver',
      );
      Get.put(CareLinkController());
      final linkedCtrl = Get.put(LinkedUsersController());

      await tester.pumpWidget(
        GetMaterialApp(
          scaffoldMessengerKey: AppSnackbar.messengerKey,
          home: const Scaffold(body: Center(child: Text('My Caregivers'))),
        ),
      );
      await tester.pumpAndSettle();

      await linkedCtrl.showCreateInviteDialog();
      await tester.pumpAndSettle();

      expect(find.text('One-Time Invite Code'), findsOneWidget);
      expect(find.text('ABCD-2345-EFGH'), findsOneWidget);
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);

      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('One-Time Invite Code'), findsNothing);
    });

    testWidgets('does not open dialog and shows friendly error on RPC failure',
        (tester) async {
      mockHandler = (request) async {
        if (request.url.path.endsWith('/rpc/create_care_link_invite')) {
          return http.Response(
            jsonEncode({
              'code': '54000',
              'message': 'Too many active invites. Revoke an existing invite first.',
            }),
            400,
            headers: {'content-type': 'application/json'},
            request: request,
          );
        }
        return http.Response(
          jsonEncode([]),
          200,
          headers: {'content-type': 'application/json'},
          request: request,
        );
      };

      final auth = Get.put(AuthController(autoInitListener: false));
      auth.user.value = UserModel(
        id: 'rx-1',
        fullName: 'Davinder Kaur',
        role: 'receiver',
      );
      Get.put(CareLinkController());
      final linkedCtrl = Get.put(LinkedUsersController());

      await tester.pumpWidget(
        GetMaterialApp(
          scaffoldMessengerKey: AppSnackbar.messengerKey,
          home: const Scaffold(body: Center(child: Text('My Caregivers'))),
        ),
      );
      await tester.pumpAndSettle();

      await linkedCtrl.showCreateInviteDialog();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('One-Time Invite Code'), findsNothing);
      expect(
        find.text(
          'Unable to generate an invite code right now. Please try again in a moment.',
        ),
        findsOneWidget,
      );
    });
  });
}
