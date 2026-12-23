import 'dart:convert';

import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/auth/views/forgotpassemail_screen.dart';
import 'package:elder_care/modules/auth/views/login_screen.dart';
import 'package:elder_care/modules/auth/views/new_password_screen.dart';
import 'package:elder_care/modules/auth/views/signup_screen.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/widgets/statussection.dart';
import 'package:elder_care/modules/dashboard/controllers/nav_controller.dart';
import 'package:elder_care/modules/profile/controllers/edit_profile_controller.dart';
import 'package:elder_care/modules/profile/views/edit_profile_screen.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:elder_care/modules/tasks/views/task_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FailingTaskRepo extends TaskRepository {
  int updateCalls = 0;

  _FailingTaskRepo();

  @override
  Future<TaskModel?> updateTask(int taskId, TaskModel model) async {
    updateCalls++;
    throw Exception('HTTP 500 server error');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();

    await Supabase.initialize(
      url: 'https://test.supabase.co',
      anonKey: 'test-anon-key',
      httpClient: MockClient((request) async {
        return http.Response(jsonEncode([]), 200,
            headers: {'content-type': 'application/json'}, request: request);
      }),
    );
  });

  setUp(() async {
    Get.testMode = false;
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  tearDown(() {
    Get.reset();
    Get.testMode = true;
  });

  group('AUTH-01 — SignUpScreen validation & limits', () {
    testWidgets('accepts valid plus-tag email and long TLD', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 1100 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final auth = Get.put(AuthController(autoInitListener: false));
      await tester.pumpWidget(const GetMaterialApp(home: SignUpScreen()));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Test User');
      await tester.enterText(fields.at(1), 'user+tag@elder.health');
      await tester.enterText(fields.at(2), 'ElderCare#2026');
      await tester.enterText(fields.at(3), 'ElderCare#2026');

      final formState = tester.state<FormState>(find.byType(Form));
      expect(formState.validate(), isTrue);
      expect(find.text('Enter a valid email'), findsNothing);
      auth.onClose();
    });

    testWidgets('truncates 5,000-character name via maxLength', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 1100 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final auth = Get.put(AuthController(autoInitListener: false));
      await tester.pumpWidget(const GetMaterialApp(home: SignUpScreen()));
      await tester.pumpAndSettle();

      final hugeName = List.filled(5000, 'अ').join();
      await tester.enterText(find.byType(TextFormField).at(0), hugeName);
      await tester.pump();

      expect(auth.nameController.text.length, 100);
      auth.onClose();
    });
  });

  group('AUTH-04 — ForgotPasswordEmailScreen & NewPasswordScreen validation & navigation', () {
    testWidgets('ForgotPasswordEmailScreen uses Form and rejects invalid email', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Get.put(AuthController(autoInitListener: false));
      await tester.pumpWidget(const GetMaterialApp(home: ForgotPasswordEmailScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Reset Password'), findsOneWidget);
      expect(find.byType(Form), findsOneWidget);

      await tester.enterText(find.byType(TextFormField), 'not-an-email');
      final formState = tester.state<FormState>(find.byType(Form));
      expect(formState.validate(), isFalse);
    });

    testWidgets('NewPasswordScreen validator rejects 6-char and weak 8-char passwords', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final auth = Get.put(AuthController(autoInitListener: false));
      auth.isPasswordRecovery.value = true;

      await tester.pumpWidget(const GetMaterialApp(home: NewPasswordScreen()));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      final formState = tester.state<FormState>(find.byType(Form));

      await tester.enterText(fields.at(0), '123456');
      await tester.enterText(fields.at(1), '123456');
      expect(formState.validate(), isFalse);

      await tester.enterText(fields.at(0), '12345678');
      await tester.enterText(fields.at(1), '12345678');
      expect(formState.validate(), isFalse);

      await tester.enterText(fields.at(0), 'ElderCare#2026');
      await tester.enterText(fields.at(1), 'ElderCare#2026');
      expect(formState.validate(), isTrue);
    });

    testWidgets('NewPasswordScreen Back button clears recovery flag and navigates to LoginScreen', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final auth = Get.put(AuthController(autoInitListener: false));
      auth.isPasswordRecovery.value = true;

      await tester.pumpWidget(const GetMaterialApp(home: NewPasswordScreen()));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Back'));
      await tester.pumpAndSettle();

      expect(auth.isPasswordRecovery.value, isFalse);
      expect(find.byType(LoginScreen), findsOneWidget);
    });
  });

  group('TASK-01 — TaskSection optimistic UI rollback', () {
    testWidgets('calls markTaskCompleted despite audio error and rolls back tile on failure', (tester) async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      for (final ch in [
        'xyz.luan/audioplayers.global',
        'xyz.luan/audioplayers',
      ]) {
        messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async {
          throw PlatformException(code: 'AUDIO_FAIL', message: 'no audio device');
        });
      }
      addTearDown(() {
        for (final ch in [
          'xyz.luan/audioplayers.global',
          'xyz.luan/audioplayers',
        ]) {
          messenger.setMockMethodCallHandler(MethodChannel(ch), null);
        }
      });

      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _FailingTaskRepo();
      final nav = Get.put(NavController());
      nav.linkedReceiverId.value = 'rx-1';

      final taskCtrl = Get.put(TaskController(taskRepository: repo));
      taskCtrl.currentReceiverId = 'rx-1';
      taskCtrl.tasks.add(const TaskModel(
        id: 1,
        receiverId: 'rx-1',
        title: 'Heart Medicine',
        repeatType: 'none',
      ));

      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(body: TaskSection(receiverIdOverride: 'rx-1')),
        ),
      );
      await tester.pumpAndSettle();

      final doneBtn = find.bySemanticsLabel('Mark Heart Medicine as completed');
      await tester.tap(doneBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));

      expect(repo.updateCalls, 1);
      expect(taskCtrl.tasks.length, 1);
      expect(find.text('Heart Medicine'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('MOOD-01 — StatusSection unknown mood fallback', () {
    testWidgets('unknown mood string renders as "Mood unavailable"', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final cgCtrl = Get.put(CaregiverDashboardController());
      cgCtrl.receiverMood.value = 'corrupted_mood_value';
      cgCtrl.moodAvailable.value = true;

      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(body: StatusSection()),
        ),
      );
      await tester.pump();

      expect(find.text('Mood unavailable'), findsOneWidget);
      expect(find.text('Feeling okay'), findsNothing);
      cgCtrl.onClose();
    });
  });

  group('IMG-01 — EditProfileScreen input hardening', () {
    testWidgets('strips non-numeric phone input and caps field lengths', (tester) async {
      tester.view.physicalSize = const Size(412 * 2, 915 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final auth = Get.put(AuthController(autoInitListener: false));
      auth.user.value = UserModel(
        id: 'u-1',
        fullName: 'Original Name',
        email: 'user@example.com',
        phone: '+919876543210',
        role: 'caregiver',
      );
      final editCtrl = Get.put(EditProfileController());

      await tester.pumpWidget(GetMaterialApp(home: EditProfileScreen()));
      await tester.pumpAndSettle();

      final textFields = find.byType(TextField);
      await tester.enterText(textFields.at(0), 'A' * 300);
      await tester.enterText(textFields.at(2), 'abc12345678901234567');
      await tester.pump();

      expect(editCtrl.nameController.text.length, EditProfileController.maxNameLength);
      expect(editCtrl.phoneController.text, '123456789012345');
      editCtrl.onClose();
    });
  });
}
