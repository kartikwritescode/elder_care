import 'package:elder_care/core/app_lifecycle_handler.dart';
import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/repositories/event_repository.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/services/location_realtime_manager.dart';
import 'package:elder_care/core/services/notification_service.dart';
import 'package:elder_care/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/schedule_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/chat/controllers/chat_controller.dart';
import 'package:elder_care/modules/dashboard/controllers/nav_controller.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeTaskRepo extends TaskRepository {
  _FakeTaskRepo(this.items, {this.failWith});

  final List<TaskModel> items;
  final Object? failWith;
  int fetchCount = 0;

  @override
  Future<List<TaskModel>> getTasks(
    String receiverId, {
    bool forceRemote = false,
    Duration maxAge = const Duration(minutes: 5),
    int pageSize = 200,
    int page = 0,
    void Function(List<TaskModel> cached)? onCacheLoaded,
  }) async {
    fetchCount++;
    if (failWith != null) {
      lastError = failWith;
      return const [];
    }
    lastError = null;
    return items;
  }
}

class _FakeEventRepo extends EventRepository {
  _FakeEventRepo(this.items);

  final List<EventModel> items;
  int fetchCount = 0;

  @override
  Future<List<EventModel>> getEvents(
    String receiverId, {
    bool forceRemote = false,
    Duration maxAge = const Duration(minutes: 5),
    DateTime? from,
    DateTime? to,
    int pageSize = 200,
    int page = 0,
    void Function(List<EventModel> cached)? onCacheLoaded,
  }) async {
    fetchCount++;
    lastError = null;
    return items;
  }
}

class _FakeCaregiverDashboardController extends CaregiverDashboardController {
  int fetchMoodCalls = 0;

  @override
  // ignore: must_call_super
  void onInit() {
    // Skip Supabase auth/FCM init in unit tests.
  }

  // ignore: must_call_super
  @override
  void onReady() {
    // Skip loadReceiver() in unit tests.
  }

  // ignore: must_call_super
  @override
  void onClose() {
    // Skip channel cleanup in unit tests.
  }

  @override
  Future<void> fetchReceiverMood() async {
    fetchMoodCalls++;
    receiverMood.value = 'very_happy';
    moodAvailable.value = true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(
        url: 'https://example.supabase.co',
        anonKey: 'test-anon-key',
      );
    } catch (_) {
      // Already initialized by another test run.
    }
  });

  setUp(() {
    Get.testMode = true;
    ChatController.activeChatIds.clear();
    ChatController.currentlyVisibleChatId = null;
    ChatController.isAppPaused = false;
  });

  tearDown(() {
    ChatController.activeChatIds.clear();
    ChatController.currentlyVisibleChatId = null;
    ChatController.isAppPaused = false;
    Get.reset();
  });

  group('BUG-11 — AppLifecycleHandler & resume deduplication', () {
    test('deduplicates consecutive hidden/paused/detached and consecutive resumed states', () {
      int resumes = 0;
      int backgrounds = 0;
      final handler = AppLifecycleHandler(
        onResume: () => resumes++,
        onBackground: () => backgrounds++,
      );

      // Android background sequence: inactive -> hidden -> paused -> detached
      handler.didChangeAppLifecycleState(AppLifecycleState.inactive);
      handler.didChangeAppLifecycleState(AppLifecycleState.hidden);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      handler.didChangeAppLifecycleState(AppLifecycleState.detached);
      expect(backgrounds, 1);
      expect(resumes, 0);

      // Duplicate resumed events fire only once
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(resumes, 1);
      expect(backgrounds, 1);

      // Second background/resume cycle fires cleanly once each
      handler.didChangeAppLifecycleState(AppLifecycleState.hidden);
      handler.didChangeAppLifecycleState(AppLifecycleState.paused);
      expect(backgrounds, 2);
      handler.didChangeAppLifecycleState(AppLifecycleState.resumed);
      expect(resumes, 2);
    });

    test('ReceiverDashboardController.shouldRunResume guards in-flight and cooldown window', () {
      final t0 = DateTime(2026, 12, 23, 18, 0, 0);

      // First resume always allowed.
      expect(
        ReceiverDashboardController.shouldRunResume(
          isResuming: false,
          lastResumeAt: null,
          now: t0,
        ),
        isTrue,
      );

      // Blocked while in flight even with force=true.
      expect(
        ReceiverDashboardController.shouldRunResume(
          isResuming: true,
          lastResumeAt: null,
          now: t0,
          force: true,
        ),
        isFalse,
      );

      // Blocked inside 3s cooldown.
      expect(
        ReceiverDashboardController.shouldRunResume(
          isResuming: false,
          lastResumeAt: t0,
          now: t0.add(const Duration(seconds: 2)),
        ),
        isFalse,
      );

      // Allowed once cooldown elapses.
      expect(
        ReceiverDashboardController.shouldRunResume(
          isResuming: false,
          lastResumeAt: t0,
          now: t0.add(const Duration(seconds: 3)),
        ),
        isTrue,
      );

      // Allowed immediately when forced.
      expect(
        ReceiverDashboardController.shouldRunResume(
          isResuming: false,
          lastResumeAt: t0,
          now: t0.add(const Duration(milliseconds: 500)),
          force: true,
        ),
        isTrue,
      );
    });
  });

  group('BUG-10b — sync_schedules refreshes TaskController, EventsController, and ScheduleController', () {
    test('updates registered controllers once with zero double fetches', () async {
      final today = DateTime(2026, 12, 23, 10, 0);
      final taskCtrl = Get.put(TaskController());
      final eventsCtrl = Get.put(EventsController());
      final schedCtrl = Get.put(ScheduleController());
      schedCtrl.selectedDate.value = today;

      final taskRepo = _FakeTaskRepo([
        TaskModel(
          id: 99,
          receiverId: 'rx-1',
          title: 'QA Alarm Test',
          datetime: today.toUtc().toIso8601String(),
          alarmEnabled: true,
          repeatType: 'none',
        ),
      ]);
      final eventRepo = _FakeEventRepo([
        EventModel(
          id: 42,
          receiverId: 'rx-1',
          title: 'Doctor Visit',
          eventTime: DateTime(2026, 12, 23, 15, 0),
          category: 'Appointment',
          notes: '',
        ),
      ]);

      final handled = await NotificationService.handleForegroundDataEvent(
        {
          'type': 'sync_schedules',
          'receiver_id': 'rx-1',
          'task_id': '99',
          'updated_at_ms': '1766500000001',
        },
        userId: 'rx-1',
        taskRepo: taskRepo,
        eventRepo: eventRepo,
        syncNativeAlarms: false,
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(handled, isTrue);
      expect(taskRepo.fetchCount, 1);
      expect(eventRepo.fetchCount, 1);
      expect(taskCtrl.tasks.map((t) => t.title).toList(), ['QA Alarm Test']);
      expect(eventsCtrl.events.map((e) => e.title).toList(), ['Doctor Visit']);
      expect(
        schedCtrl.timeline.map((item) => item.title).toList(),
        ['QA Alarm Test', 'Doctor Visit'],
      );
    });

    test('does not wipe TaskController when remote fetch fails', () async {
      final taskCtrl = Get.put(TaskController());
      taskCtrl.currentReceiverId = 'rx-1';
      taskCtrl.tasks.assignAll([
        TaskModel(
          id: 1,
          receiverId: 'rx-1',
          title: 'Existing Med',
          datetime: DateTime(2026, 12, 23, 9, 0).toUtc().toIso8601String(),
        ),
      ]);

      final taskRepo = _FakeTaskRepo(const [], failWith: Exception('offline'));
      final eventRepo = _FakeEventRepo(const []);

      await NotificationService.handleForegroundDataEvent(
        {
          'type': 'sync_schedules',
          'receiver_id': 'rx-1',
          'task_id': '2',
          'updated_at_ms': '1766500000002',
        },
        userId: 'rx-1',
        taskRepo: taskRepo,
        eventRepo: eventRepo,
        syncNativeAlarms: false,
      );
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(taskCtrl.tasks.map((t) => t.title).toList(), ['Existing Med']);
    });

    test('ignores sync_schedules targeting a different receiver_id', () async {
      final taskCtrl = Get.put(TaskController());
      final taskRepo = _FakeTaskRepo([
        TaskModel(id: 7, receiverId: 'rx-2', title: 'Other User Task'),
      ]);
      final eventRepo = _FakeEventRepo(const []);

      final handled = await NotificationService.handleForegroundDataEvent(
        {
          'type': 'sync_schedules',
          'receiver_id': 'rx-2',
          'task_id': '7',
          'updated_at_ms': '1766500000003',
        },
        userId: 'rx-1',
        taskRepo: taskRepo,
        eventRepo: eventRepo,
        syncNativeAlarms: false,
      );
      await Future<void>.delayed(Duration.zero);

      expect(handled, isTrue);
      expect(taskRepo.fetchCount, 0);
      expect(taskCtrl.tasks, isEmpty);
    });
  });

  group('BUG-10a — mood_update foreground refresh & Realtime record handling', () {
    test('mood_update FCM triggers CaregiverDashboardController.fetchReceiverMood()', () async {
      final cg = Get.put<CaregiverDashboardController>(
        _FakeCaregiverDashboardController(),
      ) as _FakeCaregiverDashboardController;

      final suppressed = await NotificationService.handleForegroundDataEvent(
        {
          'type': 'mood_update',
          'title': 'Mood Update',
          'body': 'Receiver is feeling very_happy',
        },
      );
      await Future<void>.delayed(Duration.zero);

      expect(suppressed, isFalse);
      expect(cg.fetchMoodCalls, 1);
      expect(cg.receiverMood.value, 'very_happy');
      expect(cg.moodAvailable.value, isTrue);
    });

    test('applyMoodRealtimeRecord updates today mood and clears stale date mood', () {
      final cg = _FakeCaregiverDashboardController();
      final now = DateTime(2026, 12, 23, 18, 24);

      cg.applyMoodRealtimeRecord(
        {'mood': 'very_happy', 'mood_date': '2026-12-23'},
        now: now,
      );
      expect(cg.receiverMood.value, 'very_happy');
      expect(cg.moodAvailable.value, isTrue);

      // Handles timestamp-prefixed date values cleanly.
      cg.applyMoodRealtimeRecord(
        {'mood': 'happy', 'mood_date': '2026-12-23T00:00:00Z'},
        now: now,
      );
      expect(cg.receiverMood.value, 'happy');
      expect(cg.moodAvailable.value, isTrue);

      // Clears stale previous-day mood.
      cg.applyMoodRealtimeRecord(
        {'mood': 'sad', 'mood_date': '2026-12-22'},
        now: now,
      );
      expect(cg.receiverMood.value, isEmpty);
      expect(cg.moodAvailable.value, isFalse);
    });
  });

  group('Chat push banner suppression during tab switches', () {
    test('suppresses banner when tab 1 is active even before currentlyVisibleChatId is set', () {
      final nav = Get.put(NavController());
      ChatController.activeChatIds.add('chat-123');
      ChatController.currentlyVisibleChatId = null;

      // On Home tab -> do NOT suppress.
      nav.selectedIndex.value = 0;
      expect(ChatController.shouldSuppressNotification('chat-123'), isFalse);

      // Switched to Chat tab -> suppress atomically and sync currentlyVisibleChatId.
      nav.selectedIndex.value = 1;
      expect(ChatController.shouldSuppressNotification('chat-123'), isTrue);
      expect(ChatController.currentlyVisibleChatId, 'chat-123');

      // When app is paused -> do NOT suppress.
      ChatController.handleAppPaused();
      expect(ChatController.shouldSuppressNotification('chat-123'), isFalse);

      // When app resumes on tab 1 -> suppress again.
      ChatController.handleAppResumed();
      expect(ChatController.shouldSuppressNotification('chat-123'), isTrue);
    });
  });

  group('Phase 6 — Realtime lifecycle, backoff & teardown', () {
    tearDown(() {
      LocationRealtimeManager.instance.clearAll();
    });

    test('LocationRealtimeManager pauseAll keeps listeners and reconnectDisconnected targets only dead topics', () {
      final manager = LocationRealtimeManager.instance;
      manager.subscribe('rx-live', (_) {}, connectRealtime: false);
      expect(manager.activeTopicCount, 1);
      expect(manager.listenerCountFor('rx-live'), 1);

      // No channel attached yet -> needsReconnect is true.
      expect(manager.topicNeedsReconnectForTest('rx-live'), isTrue);

      // pauseAll preserves listeners so resume can reconnect them cleanly.
      manager.pauseAll();
      expect(manager.listenerCountFor('rx-live'), 1);
      expect(manager.topicStatusForTest('rx-live'), RealtimeSubscribeStatus.closed);
      expect(manager.topicNeedsReconnectForTest('rx-live'), isTrue);

      // Without a healthy subscribed channel, hasRecentBroadcast is false.
      expect(manager.hasRecentBroadcast('rx-live'), isFalse);
    });

    test('CaregiverDashboardController.computeReconnectBackoff grows exponentially with jitter and caps at 60s', () {
      expect(
        CaregiverDashboardController.computeReconnectBackoff(0, jitterFraction: 0.0),
        const Duration(seconds: 2),
      );
      expect(
        CaregiverDashboardController.computeReconnectBackoff(1, jitterFraction: 0.5),
        const Duration(seconds: 4, milliseconds: 500),
      );
      expect(
        CaregiverDashboardController.computeReconnectBackoff(2, jitterFraction: 0.0),
        const Duration(seconds: 8),
      );
      expect(
        CaregiverDashboardController.computeReconnectBackoff(10, jitterFraction: 0.0),
        const Duration(seconds: 60),
      );
      expect(
        CaregiverDashboardController.computeReconnectBackoff(10, jitterFraction: 1.0),
        const Duration(seconds: 61),
      );
    });

    test('CaregiverDashboardController.shouldRunCaregiverResume enforces 20s cooldown', () {
      final t0 = DateTime(2026, 12, 25, 12, 0, 0);
      expect(
        CaregiverDashboardController.shouldRunCaregiverResume(
          lastResumeAt: null,
          now: t0,
        ),
        isTrue,
      );
      expect(
        CaregiverDashboardController.shouldRunCaregiverResume(
          lastResumeAt: t0,
          now: t0.add(const Duration(seconds: 10)),
        ),
        isFalse,
      );
      expect(
        CaregiverDashboardController.shouldRunCaregiverResume(
          lastResumeAt: t0,
          now: t0.add(const Duration(seconds: 20)),
        ),
        isTrue,
      );
      expect(
        CaregiverDashboardController.shouldRunCaregiverResume(
          lastResumeAt: t0,
          now: t0.add(const Duration(seconds: 2)),
          force: true,
        ),
        isTrue,
      );
    });

    test('CaregiverDashboardController.pickLatestVitalPerType selects newest row per vital from single query', () {
      final rows = [
        {'type': 'heart_rate', 'value': 78, 'timestamp': '2026-12-25T10:05:00Z'},
        {'type': 'heart_rate', 'value': 72, 'timestamp': '2026-12-25T10:00:00Z'},
        {'type': 'oxygen', 'value': 98, 'timestamp': '2026-12-25T09:50:00Z'},
        {'type': 'fall_detected', 'value': 0, 'timestamp': '2026-12-25T09:00:00Z'},
        {'type': 'oxygen', 'value': 95, 'timestamp': '2026-12-25T08:00:00Z'},
      ];

      final picked = CaregiverDashboardController.pickLatestVitalPerType(rows);
      expect(picked['heart_rate']?['value'], 78);
      expect(picked['oxygen']?['value'], 98);
      expect(picked['fall_detected']?['value'], 0);
    });

    test('CaregiverDashboardController.computeSosFlushPrune clears succeeded and poison-pill IDs after max retries', () {
      final res = CaregiverDashboardController.computeSosFlushPrune(
        pendingIds: ['ok-1', 'retry-1', 'poison-1'],
        updatedIds: {'ok-1'},
        existingRetries: {'retry-1': 1, 'poison-1': 2},
        maxRetries: 3,
      );
      expect(res.toClear, containsAll(['ok-1', 'poison-1']));
      expect(res.nextRetries, {'retry-1': 2});
    });

    test('teardownAllRealtimeChannelsForTest clears all channel references cleanly', () {
      final cg = _FakeCaregiverDashboardController();
      cg.teardownAllRealtimeChannelsForTest();
      expect(cg.vitalsChannel, isNull);
      expect(cg.stepsChannel, isNull);
      expect(cg.sosChannel, isNull);
      expect(cg.moodChannel, isNull);
      expect(cg.deviceStatusChannel, isNull);
    });
  });
}
