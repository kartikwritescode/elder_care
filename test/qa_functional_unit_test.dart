import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/message_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/services/adaptive_location_policy.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/cloudinary_service.dart';
import 'package:elder_care/core/services/notification_service.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/activity_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/schedule_controller.dart';
import 'package:elder_care/modules/chat/controllers/chat_controller.dart';
import 'package:elder_care/modules/profile/controllers/edit_profile_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _ControllableTaskRepo extends TaskRepository {
  TaskModel? nextUpdateResult;
  TaskModel? lastUpdateModel;
  TaskModel? nextCreateResult;
  Object? errorToThrow;
  int createCalls = 0;
  int updateCalls = 0;
  int deleteCalls = 0;
  bool nextDeleteResult = true;

  _ControllableTaskRepo();

  @override
  Future<List<TaskModel>> getTasks(
    String receiverId, {
    bool forceRemote = false,
    Duration maxAge = const Duration(minutes: 5),
    int pageSize = 200,
    int page = 0,
    void Function(List<TaskModel> cached)? onCacheLoaded,
  }) async {
    if (errorToThrow != null) throw errorToThrow!;
    return const [];
  }

  @override
  Future<TaskModel?> createTask(TaskModel model) async {
    createCalls++;
    if (errorToThrow != null) throw errorToThrow!;
    return nextCreateResult ??
        TaskModel(
          id: 900 + createCalls,
          receiverId: model.receiverId,
          title: model.title,
          datetime: model.datetime,
          alarmEnabled: model.alarmEnabled,
          vibrate: model.vibrate,
          repeatType: model.repeatType,
          repeatDays: model.repeatDays,
          taskType: model.taskType,
        );
  }

  @override
  Future<TaskModel?> updateTask(int taskId, TaskModel model) async {
    updateCalls++;
    lastUpdateModel = model;
    if (errorToThrow != null) throw errorToThrow!;
    return nextUpdateResult ?? model;
  }

  @override
  Future<bool> deleteTask(int taskId, String receiverId) async {
    deleteCalls++;
    if (errorToThrow != null) throw errorToThrow!;
    return nextDeleteResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
    await Supabase.initialize(
      url: 'https://unit.supabase.co',
      anonKey: 'unit-anon-key',
      httpClient: MockClient((_) async => http.Response(jsonEncode([]), 200,
          headers: {'content-type': 'application/json'})),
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
    ChatController.activeChatIds.clear();
    ChatController.currentlyVisibleChatId = null;
  });

  group('DATA / Models — safe JSON & timestamp parsing', () {
    test('UserModel.fromJson handles malformed created_at safely', () {
      final user = UserModel.fromJson({
        'id': 'u-1',
        'full_name': 'Alice',
        'created_at': 'not-a-timestamp',
      });
      expect(user.id, 'u-1');
      expect(user.fullName, 'Alice');
      expect(user.createdAt, isNull);
    });

    test('UserModel.fromJson coerces null id safely', () {
      final user = UserModel.fromJson({
        'id': null,
        'full_name': 'Alice',
      });
      expect(user.id, '');
      expect(user.fullName, 'Alice');
    });

    test('UserModel.toJson emits UTC ISO created_at', () {
      final user = UserModel(
        id: 'u-1',
        createdAt: DateTime(2026, 12, 21, 10, 0),
      );
      final encoded = user.toJson()['created_at'] as String;
      expect(encoded.endsWith('Z'), isTrue);
    });

    test('EventModel.fromMap handles malformed event_time safely', () {
      final event = EventModel.fromMap({
        'id': 1,
        'title': 'Checkup',
        'event_time': 'invalid-date',
        'category': 'Appointment',
        'notes': '',
        'receiver_id': 'rx-1',
      });
      expect(event.id, 1);
      expect(event.title, 'Checkup');
      expect(event.eventTime, isNotNull);
    });

    test('EventModel.fromMap coerces null receiver_id and string id safely', () {
      final event = EventModel.fromMap({
        'id': '42',
        'title': 'Checkup',
        'event_time': '2026-12-21T10:00:00Z',
        'receiver_id': null,
      });
      expect(event.id, 42);
      expect(event.receiverId, '');
    });

    test('TaskModel.fromMap coerces non-string repeat_days elements', () {
      final task = TaskModel.fromMap({
        'id': 1,
        'receiver_id': 'rx-1',
        'title': 'Walk',
        'repeat_days': [1, 2],
      });
      expect(task.repeatDays, ['1', '2']);
    });
  });

  group('AUTH-01 — AuthController email & password validation', () {
    test('isValidEmail accepts plus-addressed emails and modern long TLDs', () {
      expect(AuthController.isValidEmail('user+care@gmail.com'), isTrue);
      expect(AuthController.isValidEmail('family@elder.health'), isTrue);
      expect(AuthController.isValidEmail('care@support.online'), isTrue);
      expect(AuthController.isValidEmail('not-an-email'), isFalse);
      expect(AuthController.isValidEmail('<script>@x'), isFalse);
      expect(AuthController.isValidEmail('a@b'), isFalse);
    });

    test('validatePassword enforces length and rejects weak patterns', () {
      expect(AuthController.validatePassword(''), isNotNull);
      expect(AuthController.validatePassword('123456'), isNotNull);
      expect(AuthController.validatePassword('12345678'), isNotNull);
      expect(AuthController.validatePassword('aaaaaaaa'), isNotNull);
      expect(AuthController.validatePassword('password'), isNotNull);
      expect(AuthController.validatePassword('a' * 129), isNotNull);
      expect(AuthController.validatePassword('ElderCare#2026'), isNull);
    });
  });

  group('IMG-01 — EditProfileController.parsePhone & CloudinaryService validation', () {
    test('parsePhone preserves 1-, 2-, and 3-digit country codes accurately', () {
      final uae = EditProfileController.parsePhone('+971501234567');
      expect(uae.code, '+971');
      expect(uae.number, '501234567');

      final bd = EditProfileController.parsePhone('+8801712345678');
      expect(bd.code, '+880');
      expect(bd.number, '1712345678');

      final india = EditProfileController.parsePhone('+919876543210');
      expect(india.code, '+91');
      expect(india.number, '9876543210');

      final us = EditProfileController.parsePhone('+14155551234');
      expect(us.code, '+1');
      expect(us.number, '4155551234');
    });

    test('validateImageFile rejects missing, wrong-type, empty, and oversized files', () {
      final tempDir = Directory.systemTemp.createTempSync('elder_care_img_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final missing = File('${tempDir.path}/missing.jpg');
      expect(CloudinaryService.validateImageFile(missing), isNotNull);

      final wrongType = File('${tempDir.path}/doc.pdf')..writeAsBytesSync([1, 2, 3]);
      expect(CloudinaryService.validateImageFile(wrongType), isNotNull);

      final empty = File('${tempDir.path}/empty.jpg')..writeAsBytesSync([]);
      expect(CloudinaryService.validateImageFile(empty), isNotNull);

      final valid = File('${tempDir.path}/avatar.png')..writeAsBytesSync([1, 2, 3, 4]);
      expect(CloudinaryService.validateImageFile(valid), isNull);

      final oversized = File('${tempDir.path}/huge.jpg');
      final raf = oversized.openSync(mode: FileMode.write);
      raf.truncateSync(CloudinaryService.maxFileSizeBytes + 1);
      raf.closeSync();
      expect(CloudinaryService.validateImageFile(oversized), isNotNull);
    });
  });

  group('TASK-01 — TaskController validation, state reset & re-entry guards', () {
    test('startEdit resets pickedDate/pickedTime when next task has null datetime', () {
      final ctrl = TaskController(taskRepository: _ControllableTaskRepo());
      ctrl.startEdit(
        const TaskModel(
          id: 1,
          receiverId: 'rx-1',
          title: 'Scheduled Pill',
          datetime: '2026-12-25T09:30:00Z',
        ),
      );
      expect(ctrl.pickedDate, isNotNull);
      expect(ctrl.pickedTime, isNotNull);

      ctrl.startEdit(
        const TaskModel(
          id: 2,
          receiverId: 'rx-1',
          title: 'Unscheduled Note',
          datetime: null,
        ),
      );
      expect(ctrl.pickedDate, isNull);
      expect(ctrl.pickedTime, isNull);
      ctrl.onClose();
    });

    test('confirmEdit rejects empty/whitespace title', () async {
      final repo = _ControllableTaskRepo();
      final ctrl = TaskController(taskRepository: repo);
      ctrl.currentReceiverId = 'rx-1';
      ctrl.editingId = 10;
      ctrl.tasks.add(const TaskModel(id: 10, receiverId: 'rx-1', title: 'Old Title'));
      ctrl.titleController.text = '   ';

      bool? ok;
      await runZonedGuarded(() async {
        ok = await ctrl.confirmEdit();
      }, (error, _) {
        final msg = error.toString();
        if (!msg.contains('Null check operator') && !msg.contains('_controller')) {
          throw error;
        }
      });

      expect(ok, isFalse);
      expect(repo.updateCalls, 0);
      ctrl.onClose();
    });

    test('undoDelete handles repository errors without throwing', () async {
      final repo = _ControllableTaskRepo();
      final ctrl = TaskController(taskRepository: repo);
      ctrl.currentReceiverId = 'rx-1';
      final task = const TaskModel(id: 30, receiverId: 'rx-1', title: 'Walk');
      ctrl.tasks.add(task);

      await runZonedGuarded(() async {
        await ctrl.deleteTaskWithUndo(task, 0);
        expect(ctrl.tasks, isEmpty);

        repo.errorToThrow = Exception('HTTP 500');
        await ctrl.undoDelete();
      }, (error, _) {
        final msg = error.toString();
        if (!msg.contains('Null check operator') && !msg.contains('_controller')) {
          throw error;
        }
      });

      expect(ctrl.tasks, isEmpty);
      ctrl.onClose();
    });

    test('addTask rejects 5,000-character Hindi/emoji/HTML title', () async {
      final repo = _ControllableTaskRepo();
      final ctrl = TaskController(taskRepository: repo);
      ctrl.currentReceiverId = 'rx-1';
      ctrl.titleController.text = 'दवाई 💊 <script>"'.padRight(5000, 'x');

      bool? ok;
      await runZonedGuarded(() async {
        ok = await ctrl.addTask();
      }, (error, _) {
        final msg = error.toString();
        if (!msg.contains('Null check operator') && !msg.contains('_controller')) {
          throw error;
        }
      });

      expect(ok, isFalse);
      expect(repo.createCalls, 0);
      ctrl.onClose();
    });

    test('addTask guards against rapid double-tap calls', () async {
      final repo = _ControllableTaskRepo();
      final ctrl = TaskController(taskRepository: repo);
      ctrl.currentReceiverId = 'rx-1';
      ctrl.titleController.text = 'Evening Walk';

      await Future.wait([ctrl.addTask(), ctrl.addTask()]);
      expect(repo.createCalls, 1);
      ctrl.onClose();
    });
  });

  group('CHAT-01 — Sorted merge, deduplication & visibility lifecycle', () {
    test('mergeIncomingMessage keeps descending order on out-of-order replays and deduplicates', () {
      final ctrl = ChatController();
      final newer = MessageModel(
        id: 200,
        chatId: 'c1',
        senderId: 'u1',
        content: 'Newer message',
        createdAt: DateTime.utc(2026, 12, 21, 10, 5),
        isSeen: false,
      );
      final olderReplay = MessageModel(
        id: 199,
        chatId: 'c1',
        senderId: 'u2',
        content: 'Older delayed replay',
        createdAt: DateTime.utc(2026, 12, 21, 10, 0),
        isSeen: false,
      );

      expect(ctrl.mergeIncomingMessage(newer, prepend: true), isTrue);
      expect(ctrl.mergeIncomingMessage(olderReplay, prepend: true), isTrue);
      expect(ctrl.mergeIncomingMessage(newer, prepend: true), isFalse);

      expect(ctrl.messages.length, 2);
      expect(ctrl.messages.first.id, 200);
      expect(ctrl.messages.last.id, 199);
      ctrl.onClose();
    });

    test('handleAppPaused clears and handleAppResumed restores currentlyVisibleChatId', () {
      ChatController.activeChatIds.add('chat-42');
      ChatController.currentlyVisibleChatId = 'chat-42';

      ChatController.handleAppPaused();
      expect(ChatController.currentlyVisibleChatId, isNull);

      ChatController.handleAppResumed();
      expect(ChatController.currentlyVisibleChatId, 'chat-42');
    });
  });

  group('PUSH-01 — Notification tab routing', () {
    test('resolveTabForNotification maps notification types to expected tabs', () {
      expect(NotificationService.resolveTabForNotification({'type': 'chat'}), 1);
      expect(NotificationService.resolveTabForNotification({'type': 'sos'}), 2);
      expect(NotificationService.resolveTabForNotification({'type': 'location_alert'}), 2);
      expect(NotificationService.resolveTabForNotification({'type': 'task_completed'}), 0);
      expect(NotificationService.resolveTabForNotification({'type': 'event_added'}), 0);
      expect(NotificationService.resolveTabForNotification({'type': 'mood_update'}), 0);
      expect(NotificationService.resolveTabForNotification({'type': 'unknown'}), isNull);
    });
  });

  group('MOOD-01 / EVT-01 / AUTH-05 — Timezone & lifecycle regressions', () {
    test('AdaptiveLocationPolicy.parseServerTimestampToLocal handles +05:30 offset', () {
      const rawOffset = '2026-12-21T10:00:00+05:30';
      final parsed = AdaptiveLocationPolicy.parseServerTimestampToLocal(rawOffset);
      expect(parsed, isNotNull);
      expect(parsed!.toUtc(), DateTime.utc(2026, 12, 21, 4, 30));
    });

    test('ScheduleController.buildTimelineForDay handles exact boundary dates', () {
      final day = DateTime(2026, 12, 21);
      final eventAtEnd = EventModel(
        id: 5,
        title: 'Midnight Next Day',
        eventTime: DateTime(2026, 12, 22, 0, 0),
        category: 'General',
        notes: '',
        receiverId: 'rx-1',
      );
      final items = ScheduleController.buildTimelineForDay(
        day: day,
        tasks: const [],
        events: [eventAtEnd],
      );
      expect(items, isEmpty);
    });

    test('TaskController.markTaskCompleted rolls back one-time task on update failure', () async {
      final repo = _ControllableTaskRepo()..errorToThrow = Exception('HTTP 500');
      final ctrl = TaskController(taskRepository: repo);
      ctrl.currentReceiverId = 'rx-1';
      final task = const TaskModel(id: 55, receiverId: 'rx-1', title: 'Morning Tea');
      ctrl.tasks.add(task);

      final ok = await ctrl.markTaskCompleted(task, 0, showFeedback: false);
      expect(ok, isFalse);
      expect(ctrl.tasks.length, 1);
      expect(ctrl.tasks.first.id, 55);
      ctrl.onClose();
    });

    test('ActivityController watcher cancels cleanly on onClose (AUTH-05)', () {
      final ctrl = ActivityController();
      ctrl.onInit();
      expect(ctrl.isWatcherRunning, isTrue);
      ctrl.onClose();
      expect(ctrl.isWatcherRunning, isFalse);
    });

    test('TaskController.resetState clears receiver and form state (AUTH-05)', () {
      final ctrl = TaskController(taskRepository: _ControllableTaskRepo());
      ctrl.currentReceiverId = 'rx-old';
      ctrl.titleController.text = 'Stale Task';
      ctrl.pickedDate = DateTime(2026, 12, 25);
      ctrl.pickedTime = const TimeOfDay(hour: 8, minute: 0);
      ctrl.tasks.add(const TaskModel(id: 1, receiverId: 'rx-old', title: 'Old'));

      ctrl.resetState();
      expect(ctrl.currentReceiverId, isNull);
      expect(ctrl.tasks, isEmpty);
      expect(ctrl.pickedDate, isNull);
      expect(ctrl.pickedTime, isNull);
      ctrl.onClose();
    });
  });
}
