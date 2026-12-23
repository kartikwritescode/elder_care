import 'dart:async';
import 'dart:convert';

import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/repositories/event_repository.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/repositories/user_repository.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/location_realtime_manager.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/care_link_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/chat/controllers/chat_controller.dart';
import 'package:elder_care/modules/chat/views/direct_chat.dart';
import 'package:elder_care/modules/dashboard/controllers/nav_controller.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

typedef _Handler = Future<http.Response> Function(http.Request req);

class _FakeSupabaseBackend {
  _Handler handler = (_) async =>
      http.Response('[]', 200, headers: {'content-type': 'application/json'});
  final List<http.Request> requests = [];

  void reset() {
    requests.clear();
    handler = (_) async =>
        http.Response('[]', 200, headers: {'content-type': 'application/json'});
  }

  MockClient createClient() {
    return MockClient((req) async {
      requests.add(req);
      return handler(req).then((res) => http.Response(
            res.body,
            res.statusCode,
            headers: res.headers,
            request: req,
          ));
    });
  }
}

http.Response _json(
  Object? body, {
  int status = 200,
  Map<String, String>? headers,
  http.Request? request,
}) {
  return http.Response(
    jsonEncode(body),
    status,
    headers: {
      'content-type': 'application/json',
      ...?headers,
    },
    request: request,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final backend = _FakeSupabaseBackend();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();

    await Supabase.initialize(
      url: 'https://qa.supabase.co',
      anonKey: 'qa-anon-key',
      httpClient: backend.createClient(),
    );
  });

  setUp(() async {
    Get.testMode = false;
    backend.reset();
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  tearDown(() {
    LocationRealtimeManager.instance.clearAll();
    Get.reset();
    Get.testMode = true;
    ChatController.activeChatIds.clear();
    ChatController.currentlyVisibleChatId = null;
  });

  group('LINK-02 — Caregiver with 5 receivers & rapid switching', () {
    test('CaregiverDashboardController.loadReceiver populates all 5 linked receivers and switches cleanly', () async {
      final nav = Get.put(NavController());
      Get.put(TaskController());
      Get.put(EventsController());
      final cgCtrl = Get.put(CaregiverDashboardController());

      await Supabase.instance.client.auth.recoverSession(
        jsonEncode({
          'access_token':
              'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJjZy0xIiwiZXhwIjoyMDAwMDAwMDAwfQ.sig',
          'refresh_token': 'rt-1',
          'token_type': 'bearer',
          'expires_in': 3600,
          'user': {
            'id': 'cg-1',
            'aud': 'authenticated',
            'role': 'authenticated',
            'email': 'cg@example.com',
            'app_metadata': {},
            'user_metadata': {},
            'created_at': '2026-01-01T00:00:00Z',
          },
        }),
      );

      backend.handler = (req) async {
        if (req.url.path.contains('/rest/v1/care_links')) {
          return _json([
            {'receiver_id': 'rx-1'},
            {'receiver_id': 'rx-2'},
            {'receiver_id': 'rx-3'},
            {'receiver_id': 'rx-4'},
            {'receiver_id': 'rx-5'},
          ]);
        }
        if (req.url.path.contains('/rest/v1/rpc/get_linked_partner_profiles')) {
          return _json([
            {'id': 'rx-1', 'full_name': 'Receiver 1', 'role': 'receiver'},
            {'id': 'rx-2', 'full_name': 'Receiver 2', 'role': 'receiver'},
            {'id': 'rx-3', 'full_name': 'Receiver 3', 'role': 'receiver'},
            {'id': 'rx-4', 'full_name': 'Receiver 4', 'role': 'receiver'},
            {'id': 'rx-5', 'full_name': 'Receiver 5', 'role': 'receiver'},
          ]);
        }
        return _json([]);
      };

      await cgCtrl.loadReceiver();

      expect(cgCtrl.linkedReceivers.length, 5);
      expect(cgCtrl.receiverId.value, 'rx-1');
      expect(nav.linkedReceiverId.value, 'rx-1');

      await cgCtrl.switchReceiver('rx-3');
      expect(cgCtrl.receiverId.value, 'rx-3');
      expect(nav.linkedReceiverId.value, 'rx-3');
      cgCtrl.onClose();
      LocationRealtimeManager.instance.clearAll();
    });

    test('DirectChatResolverController clears stale cached chat when no links remain', () async {
      final auth = Get.put(AuthController(autoInitListener: false));
      auth.user.value = UserModel(id: 'cg-1', fullName: 'Caregiver', role: 'caregiver');
      final nav = Get.put(NavController());
      nav.linkedReceiverId.value = 'rx-2';

      await CacheService.instance.set(
        CacheService.userKey('cg-1', 'direct_chat_info:rx-2'),
        {
          'partnerId': 'rx-2',
          'partnerName': 'Unlinked Old Partner',
          'partnerImage': null,
          'partnerPhone': null,
          'chatId': 'chat-old',
        },
      );

      backend.handler = (req) async => _json([]);

      final resolver = DirectChatResolverController();
      await resolver.resolve();

      expect(resolver.partnerId.value, isNull);
      expect(resolver.chatId.value, isNull);
    });

    test('TaskController.loadTasksForReceiver discards stale slow response from A after switching to B', () async {
      final completerA = Completer<List<TaskModel>>();
      final completerB = Completer<List<TaskModel>>();

      final taskRepo = _AsyncTaskRepo({
        'rx-A': () => completerA.future,
        'rx-B': () => completerB.future,
      });

      final ctrl = TaskController(taskRepository: taskRepo);

      final loadA = ctrl.loadTasksForReceiver('rx-A');
      final loadB = ctrl.loadTasksForReceiver('rx-B');

      completerB.complete(const [
        TaskModel(id: 2, receiverId: 'rx-B', title: 'Receiver B Pill'),
      ]);
      await loadB;
      expect(ctrl.currentReceiverId, 'rx-B');
      expect(ctrl.tasks.first.title, 'Receiver B Pill');

      completerA.complete(const [
        TaskModel(id: 1, receiverId: 'rx-A', title: 'Receiver A Pill'),
      ]);
      await loadA;
      expect(ctrl.currentReceiverId, 'rx-B');
      expect(ctrl.tasks.first.title, 'Receiver B Pill');
      ctrl.onClose();
    });
  });

  group('AUTH-05 — Logout & role switch resets CareLinkController', () {
    test('performLogoutCleanup clears activeInvite, pendingConsents, and careIdController', () async {
      final auth = Get.put(AuthController(autoInitListener: false));
      auth.user.value = UserModel(id: 'rx-1', fullName: 'Old Receiver', role: 'receiver');

      final careLink = Get.put(CareLinkController(), permanent: true);
      careLink.activeInvite.value = CareLinkInvite(
        inviteId: 'inv-1',
        code: 'ABCD1234EFGH',
        expiresAt: DateTime.now().add(const Duration(minutes: 30)),
      );
      careLink.pendingConsents.add(
        PendingCareLinkConsent(
          consentId: 'cons-1',
          caregiverId: 'cg-old',
          caregiverName: 'Old Caregiver',
          expiresAt: DateTime.now().add(const Duration(hours: 24)),
        ),
      );
      careLink.careIdController.text = 'ABCD-1234-EFGH';

      await auth.performLogoutCleanup(userId: 'rx-1', skipPlatformCalls: true);

      expect(careLink.activeInvite.value, isNull);
      expect(careLink.pendingConsents, isEmpty);
      expect(careLink.careIdController.text, '');
    });
  });

  group('AUTH-03 — Stale role:null cache forces remote refresh', () {
    test('UserRepository.getUser refreshes remotely when cached role is null', () async {
      await CacheService.instance.set(
        CacheService.userKey('u-role', 'profile'),
        {'id': 'u-role', 'full_name': 'New User', 'role': null},
      );

      int remoteCalls = 0;
      backend.handler = (req) async {
        remoteCalls++;
        return _json({'id': 'u-role', 'full_name': 'New User', 'role': 'caregiver'});
      };

      final repo = UserRepository(supabase: Supabase.instance.client);
      final user = await repo.getUser('u-role');

      expect(remoteCalls, 1);
      expect(user?.role, 'caregiver');
    });
  });

  group('MOOD-01 — Optimistic rollback & UTC 2-hour cooldown across midnight', () {
    test('submitMood rolls back all mood state on HTTP 500', () async {
      backend.handler = (req) async {
        if (req.url.path.contains('/rest/v1/mood_tracking')) {
          return _json({'message': 'Internal Server Error'}, status: 500);
        }
        return _json([]);
      };

      final rxCtrl = ReceiverDashboardController();
      rxCtrl.selectedMood.value = '';
      rxCtrl.moodSubmittedToday.value = false;
      rxCtrl.shouldShowMoodDialog.value = true;

      await runZonedGuarded(() async {
        await rxCtrl.submitMood('happy');
      }, (error, _) {
        final msg = error.toString();
        if (!msg.contains('Null check operator') && !msg.contains('_controller')) {
          throw error;
        }
      });

      expect(rxCtrl.selectedMood.value, '');
      expect(rxCtrl.moodSubmittedToday.value, isFalse);
      expect(rxCtrl.shouldShowMoodDialog.value, isTrue);
      rxCtrl.onClose();
    });

    test('checkTodayMood enforces 2h cooldown from latest UTC updated_at even across midnight', () async {
      final thirtyFiveMinAgoUtc = DateTime.now()
          .toUtc()
          .subtract(const Duration(minutes: 35))
          .toIso8601String();
      Uri? capturedUri;

      backend.handler = (req) async {
        if (req.url.path.contains('/rest/v1/mood_tracking')) {
          capturedUri = req.url;
          return _json({
            'mood': 'happy',
            'mood_date': '2026-12-20',
            'updated_at': thirtyFiveMinAgoUtc,
          });
        }
        return _json([]);
      };

      final rxCtrl = ReceiverDashboardController();
      await rxCtrl.checkTodayMood();

      expect(capturedUri?.queryParameters.containsKey('mood_date'), isFalse);
      expect(rxCtrl.shouldShowMoodDialog.value, isFalse);
      expect(rxCtrl.moodSubmittedToday.value, isFalse);
      rxCtrl.onClose();
    });
  });

  group('EVT-01 — EventsController safety & error reporting', () {
    test('confirmEdit returns false safely when currentReceiverId is null', () async {
      final ctrl = EventsController();
      ctrl.editingId = 10;
      ctrl.titleController.text = 'Clinic Visit';
      ctrl.pickedDate = DateTime.now().add(const Duration(days: 1));
      ctrl.pickedTime = const TimeOfDay(hour: 10, minute: 0);
      ctrl.currentReceiverId = null;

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
      ctrl.onClose();
    });

    test('EventRepository.createEvent records lastError on HTTP 401/403/409/500', () async {
      final repo = EventRepository(supabase: Supabase.instance.client);
      final event = EventModel(
        title: 'Clinic Visit',
        eventTime: DateTime.now().add(const Duration(days: 2)),
        category: 'Appointment',
        notes: 'Bring reports',
        receiverId: 'rx-1',
      );

      for (final status in [401, 403, 409, 500]) {
        backend.handler = (_) async => _json({'message': 'error $status'}, status: status);
        final res = await repo.createEvent(event);
        expect(res, isNull);
        expect(repo.lastError, isNotNull);
      }
    });
  });

  group('TASK-01 — TaskRepository records lastError on HTTP failures', () {
    test('getTasks records lastError and returns empty list on 401/403/409/500 when uncached', () async {
      final repo = TaskRepository(supabase: Supabase.instance.client);
      for (final status in [401, 403, 409, 500]) {
        backend.handler = (_) async => _json({'message': 'fail $status'}, status: status);
        final list = await repo.getTasks('rx-uncached-$status', forceRemote: true);
        expect(list, isEmpty);
        expect(repo.lastError, isNotNull);
      }
    });
  });

  group('CHAT-01 — Optimistic echo, length cap & failure queue', () {
    test('sendMessage inserts optimistic row and reconciles with server row without Realtime', () async {
      backend.handler = (req) async {
        if (req.url.path.contains('/rest/v1/messages') && req.method == 'POST') {
          return _json(
            {
              'id': 1,
              'chat_id': 'chat-1',
              'sender_id': 'cg-1',
              'content': 'Hello!',
              'created_at': '2026-12-21T10:00:00Z',
              'is_seen': false,
            },
            status: 201,
          );
        }
        if (req.url.path.contains('/functions/v1/send-fcm')) {
          return _json({'ok': true});
        }
        return _json([]);
      };

      final ctrl = ChatController(supabase: Supabase.instance.client);
      ctrl.initChat(
        chatId: 'chat-1',
        partnerId: 'rx-1',
        partnerName: 'Receiver',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final sent = await ctrl.sendMessage('Hello!');
      expect(sent, isTrue);
      expect(ctrl.messages.length, 1);
      expect(ctrl.messages.first.id, 1);
      expect(ctrl.messages.first.content, 'Hello!');
      expect(ctrl.isSending.value, isFalse);
      ctrl.onClose();
    });

    test('sendMessage rejects messages over maxMessageLength', () async {
      final ctrl = ChatController(supabase: Supabase.instance.client);
      ctrl.initChat(chatId: 'chat-1', partnerId: 'rx-1', partnerName: 'Receiver');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      bool? sent;
      await runZonedGuarded(() async {
        sent = await ctrl.sendMessage('x' * (ChatController.maxMessageLength + 1));
      }, (error, _) {
        final msg = error.toString();
        if (!msg.contains('Null check operator') && !msg.contains('_controller')) {
          throw error;
        }
      });

      expect(sent, isFalse);
      expect(ctrl.messages, isEmpty);
      ctrl.onClose();
    });

    test('sendMessage moves failed message into failedMessages and clears on retry success', () async {
      int insertCalls = 0;
      backend.handler = (req) async {
        if (req.url.path.contains('/rest/v1/messages') && req.method == 'POST') {
          insertCalls++;
          if (insertCalls == 1) {
            return _json({'message': 'timeout/500'}, status: 500);
          }
          return _json(
            {
              'id': 2,
              'chat_id': 'chat-1',
              'sender_id': 'cg-1',
              'content': 'Are you okay?',
              'created_at': '2026-12-21T10:01:00Z',
              'is_seen': false,
            },
            status: 201,
          );
        }
        if (req.url.path.contains('/functions/v1/send-fcm')) {
          return _json({'ok': true});
        }
        return _json([]);
      };

      final ctrl = ChatController(supabase: Supabase.instance.client);
      ctrl.initChat(chatId: 'chat-1', partnerId: 'rx-1', partnerName: 'Receiver');
      await Future<void>.delayed(const Duration(milliseconds: 50));

      await runZonedGuarded(() async {
        final firstOk = await ctrl.sendMessage('Are you okay?');
        expect(firstOk, isFalse);
        expect(ctrl.messages, isEmpty);
        expect(ctrl.failedMessages.length, 1);

        final retryOk = await ctrl.retryMessage(ctrl.failedMessages.first);
        expect(retryOk, isTrue);
        expect(ctrl.failedMessages, isEmpty);
        expect(ctrl.messages.any((m) => m.id == 2), isTrue);
      }, (error, _) {
        final msg = error.toString();
        if (!msg.contains('Null check operator') && !msg.contains('_controller')) {
          throw error;
        }
      });

      ctrl.onClose();
    });
  });
}

class _AsyncTaskRepo extends TaskRepository {
  final Map<String, Future<List<TaskModel>> Function()> loaders;

  _AsyncTaskRepo(this.loaders);

  @override
  Future<List<TaskModel>> getTasks(
    String receiverId, {
    bool forceRemote = false,
    Duration maxAge = const Duration(minutes: 5),
    int pageSize = 200,
    int page = 0,
    void Function(List<TaskModel> cached)? onCacheLoaded,
  }) async {
    return loaders[receiverId]!();
  }
}
