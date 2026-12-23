import 'dart:async';

import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/message_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/models/timeline_item.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/schedule_controller.dart';
import 'package:elder_care/modules/care_receiver/widgets/mood_dialog.dart';
import 'package:elder_care/modules/caregiver/views/care_link_screen.dart';
import 'package:elder_care/modules/chat/controllers/chat_controller.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    Get.testMode = true;
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  tearDown(() {
    Get.reset();
    ChatController.activeChatIds.clear();
    ChatController.currentlyVisibleChatId = null;
  });

  group('ChatController deadlock/dedup & MessageModel safe casts', () {
    test('mergeIncomingMessage deduplicates duplicate message IDs', () {
      final controller = ChatController();
      final msg1 = MessageModel(
        id: 101,
        chatId: 'chat_1',
        senderId: 'user_a',
        content: 'Hello',
        createdAt: DateTime(2026, 6, 1, 10, 0),
        isSeen: false,
      );
      final duplicate = MessageModel(
        id: 101,
        chatId: 'chat_1',
        senderId: 'user_a',
        content: 'Hello duplicate',
        createdAt: DateTime(2026, 6, 1, 10, 0),
        isSeen: true,
      );
      final msg2 = MessageModel(
        id: 102,
        chatId: 'chat_1',
        senderId: 'user_b',
        content: 'Hi!',
        createdAt: DateTime(2026, 6, 1, 10, 1),
        isSeen: false,
      );

      expect(controller.mergeIncomingMessage(msg1), true);
      expect(controller.mergeIncomingMessage(duplicate), false);
      expect(controller.mergeIncomingMessage(msg2), true);
      expect(controller.messages.length, 2);
      expect(controller.messages.first.id, 102);
      expect(controller.messages.last.content, 'Hello');
    });

    test('sendMessage does not deadlock isSending on empty or uninitialized calls', () async {
      final controller = ChatController();

      expect(await controller.sendMessage('   '), false);
      expect(controller.isSending.value, false);

      expect(await controller.sendMessage('Hello without chat'), false);
      expect(controller.isSending.value, false);
    });

    test('MessageModel.fromJson safely coerces missing/string types', () {
      final msg = MessageModel.fromJson({
        'id': '42',
        'chat_id': 99,
        'sender_id': null,
        'content': null,
        'created_at': 'not-a-date',
        'is_seen': 1,
      });

      expect(msg.id, 42);
      expect(msg.chatId, '99');
      expect(msg.senderId, '');
      expect(msg.content, '');
      expect(msg.isSeen, false);
    });
  });

  group('MoodDialog widget tests', () {
    testWidgets('shows explicit close button and ignores rapid double taps', (tester) async {
      final selectedMood = ''.obs;
      final isSubmitting = false.obs;
      int submitCalls = 0;
      bool closed = false;
      final completer = Completer<void>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoodDialogContent(
              showAnimation: false,
              moodOptions: const [
                {'key': 'happy', 'emoji': '😃'},
                {'key': 'sad', 'emoji': '😔'},
              ],
              selectedMood: selectedMood,
              isSubmitting: isSubmitting,
              onSubmit: (mood) async {
                submitCalls++;
                isSubmitting.value = true;
                await completer.future;
                isSubmitting.value = false;
              },
              onClose: () {
                closed = true;
              },
            ),
          ),
        ),
      );

      // Tap close button
      final closeBtn = find.byIcon(Icons.close);
      expect(closeBtn, findsOneWidget);
      await tester.tap(closeBtn);
      await tester.pump();
      expect(closed, true);

      // Rapid double-tap on mood emoji invokes onSubmit only ONCE
      final emojiFinder = find.text('😃');
      await tester.tap(emojiFinder);
      await tester.pump();
      await tester.tap(emojiFinder, warnIfMissed: false);
      await tester.pump();

      expect(submitCalls, 1);

      // Complete pending submission and confirm clean reset
      completer.complete();
      await tester.pumpAndSettle();
      expect(isSubmitting.value, false);
    });

    testWidgets('auto-closes smoothly on mood tap without waiting for submit', (tester) async {
      final selectedMood = 'neutral'.obs;
      final isSubmitting = false.obs;
      String? submittedMood;
      String? observedPrevMood;
      int closeCalls = 0;
      final completer = Completer<void>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MoodDialogContent(
              showAnimation: false,
              moodOptions: const [
                {'key': 'happy', 'emoji': '😃'},
                {'key': 'neutral', 'emoji': '😐'},
              ],
              selectedMood: selectedMood,
              isSubmitting: isSubmitting,
              onSubmit: (mood) async {
                observedPrevMood = selectedMood.value;
                submittedMood = mood;
                isSubmitting.value = true;
                await completer.future;
                isSubmitting.value = false;
              },
              onClose: () {
                closeCalls++;
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('😃'));
      await tester.pump();

      expect(submittedMood, 'happy');
      // Ensures onSubmit can snapshot the previous mood before optimistic update.
      expect(observedPrevMood, 'neutral');
      expect(closeCalls, 0);

      // Advance past the brief visual feedback delay while submit is STILL pending.
      await tester.pump(const Duration(milliseconds: 200));
      expect(closeCalls, 1);

      // Complete pending submit and ensure no errors or duplicate close calls.
      completer.complete();
      await tester.pumpAndSettle();
      expect(closeCalls, 1);
      expect(isSubmitting.value, false);
    });
  });

  group('CareLinkScreen OTP controller disposal', () {
    testWidgets('OtpInputRow creates and cleanly disposes all 6 controllers and focus nodes', (tester) async {
      String latestValue = '';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: OtpInputRow(
              width: 360,
              onChanged: (v) => latestValue = v,
            ),
          ),
        ),
      );

      final state = tester.state<OtpInputRowState>(find.byType(OtpInputRow));
      expect(state.boxes.length, 6);
      expect(state.nodes.length, 6);

      // Enter text in first box to verify callback works before disposal.
      await tester.enterText(find.byType(TextField).first, '5');
      await tester.pump();
      expect(latestValue, startsWith('5'));

      final boxes = List<TextEditingController>.from(state.boxes);
      final nodes = List<FocusNode>.from(state.nodes);

      // Unmount widget to trigger dispose()
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();

      // Calling addListener on a disposed ChangeNotifier throws FlutterError in debug mode.
      for (final c in boxes) {
        expect(() => c.addListener(() {}), throwsFlutterError);
      }
      for (final n in nodes) {
        expect(() => n.addListener(() {}), throwsFlutterError);
      }
    });
  });

  group('AuthController.performLogoutCleanup & DiceBear privacy', () {
    test('clears user state, recovery flag, task/event/schedule controllers, and user cache', () async {
      const uid = 'user_logout_123';
      await CacheService.instance.set(CacheService.userKey(uid, 'profile'), {'id': uid});
      await CacheService.instance.set(CacheService.userKey(uid, 'tasks'), []);

      final auth = Get.put(AuthController(autoInitListener: false));
      auth.user.value = UserModel(id: uid, fullName: 'Alice', role: 'receiver');
      auth.isPasswordRecovery.value = true;

      final taskCtrl = Get.put(TaskController());
      taskCtrl.currentReceiverId = uid;
      taskCtrl.tasks.add(const TaskModel(id: 1, receiverId: uid, title: 'Pill'));

      final eventsCtrl = Get.put(EventsController());
      eventsCtrl.currentReceiverId = uid;
      eventsCtrl.events.add(
        EventModel(
          id: 2,
          title: 'Visit',
          eventTime: DateTime(2026, 6, 1, 10),
          category: 'Appointment',
          notes: '',
          receiverId: uid,
        ),
      );

      final scheduleCtrl = Get.put(ScheduleController());
      scheduleCtrl.timeline.add(
        TimelineItem(
          type: TimelineType.task,
          id: 1,
          title: 'Pill',
          time: DateTime(2026, 6, 1, 8),
        ),
      );

      ChatController.activeChatIds.add('chat_abc');
      ChatController.currentlyVisibleChatId = 'chat_abc';

      await auth.performLogoutCleanup(userId: uid, skipPlatformCalls: true);

      expect(auth.user.value, isNull);
      expect(auth.isPasswordRecovery.value, false);
      expect(taskCtrl.tasks, isEmpty);
      expect(taskCtrl.currentReceiverId, isNull);
      expect(eventsCtrl.events, isEmpty);
      expect(eventsCtrl.currentReceiverId, isNull);
      expect(Get.isRegistered<ScheduleController>(), false);
      expect(ChatController.activeChatIds, isEmpty);
      expect(ChatController.currentlyVisibleChatId, isNull);
      expect(CacheService.instance.get(CacheService.userKey(uid, 'profile')), isNull);
      expect(CacheService.instance.get(CacheService.userKey(uid, 'tasks')), isNull);
    });

    test('defaultAvatarUrl seeds DiceBear with user ID rather than raw email', () {
      final url = AuthController.defaultAvatarUrl('uuid-9876-abcd');
      expect(url, contains('seed=uuid-9876-abcd'));
      expect(url, isNot(contains('@')));
    });
  });
}
