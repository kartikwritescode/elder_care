import 'dart:async';
import 'dart:convert';

import 'package:elder_care/app/widgets/app_cached_image.dart';
import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/repositories/event_repository.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/services/alarm_sync_service.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _DelayedTaskRepo extends TaskRepository {
  int fetchCount = 0;
  final Completer<void>? gate;

  _DelayedTaskRepo({this.gate});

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
    if (fetchCount == 1 && gate != null) {
      await gate!.future;
    }
    lastError = null;
    return const [];
  }
}

class _NoopEventRepo extends EventRepository {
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
    lastError = null;
    return const [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  group('Cloudinary URL transform helper', () {
    test('inserts f_auto,q_auto,w_300,h_300,c_fill for Cloudinary upload URLs', () {
      const input =
          'https://res.cloudinary.com/demo/image/upload/v1700000000/eldercare/avatar_1.jpg';
      final result = AppCachedImage.optimizeCloudinaryUrl(input);
      expect(
        result,
        'https://res.cloudinary.com/demo/image/upload/f_auto,q_auto,w_300,h_300,c_fill/v1700000000/eldercare/avatar_1.jpg',
      );
    });

    test('supports custom dimensions and avoids double-transforming', () {
      const input = 'https://res.cloudinary.com/demo/image/upload/avatar.png';
      final once = AppCachedImage.optimizeCloudinaryUrl(input, width: 96, height: 96);
      final twice = AppCachedImage.optimizeCloudinaryUrl(once, width: 96, height: 96);
      expect(
        once,
        'https://res.cloudinary.com/demo/image/upload/f_auto,q_auto,w_96,h_96,c_fill/avatar.png',
      );
      expect(twice, once);
    });

    test('leaves non-Cloudinary URLs untouched', () {
      const dicebear = 'https://api.dicebear.com/7.x/avataaars/png?seed=alice';
      const unsplash = 'https://images.unsplash.com/photo-123?w=800';
      const nonUpload = 'https://res.cloudinary.com/demo/video/upload/clip.mp4';
      expect(AppCachedImage.optimizeCloudinaryUrl(dicebear), dicebear);
      expect(AppCachedImage.optimizeCloudinaryUrl(unsplash), unsplash);
      expect(AppCachedImage.optimizeCloudinaryUrl(nonUpload), nonUpload);
      expect(AppCachedImage.optimizeCloudinaryUrl(''), '');
    });
  });

  group('Batch multi-caregiver fan-out & trailing resync', () {
    test('flushPendingDoseEventsWithAdapters sends one batched notification across multiple caregivers', () async {
      final batchCalls = <List<String>>[];
      final sentNotifs = <String>{};

      final ok = await AlarmSyncService.flushPendingDoseEventsWithAdapters(
        userId: 'rx-1',
        claimEvents: () async => [
          {
            'client_event_id': 'evt-batch-1',
            'root_task_id': '101',
            'action': 'taken',
            'title': 'Metformin',
            'scheduled_for_ms': DateTime(2026, 12, 25, 8, 0).millisecondsSinceEpoch,
            'acted_at_ms': DateTime(2026, 12, 25, 8, 2).millisecondsSinceEpoch,
            'local_date': '2026-12-25',
            'snooze_count': 0,
          },
        ],
        releaseClaims: (_) async {},
        clearEvents: (_) async {},
        claimNotification: (eid) async => sentNotifs.add(eid),
        releaseNotification: (eid) async => sentNotifs.remove(eid),
        getCaregiverIds: () async => ['cg-1', 'cg-2', 'cg-3'],
        sendBatchOutcomeNotification: ({
          required caregiverIds,
          required title,
          required action,
          required alarmId,
          required snoozeCount,
          required clientEventId,
        }) async {
          batchCalls.add(caregiverIds);
          return true;
        },
        recordEventRpc: (_) async => {'inserted': true, 'duplicate': false},
      );

      expect(ok, isTrue);
      expect(batchCalls.length, 1);
      expect(batchCalls.first, ['cg-1', 'cg-2', 'cg-3']);
    });

    test('flushPendingDoseEventsWithAdapters executes trailing pass on concurrent call', () async {
      int claimCount = 0;
      final gate = Completer<void>();

      Future<bool> run() => AlarmSyncService.flushPendingDoseEventsWithAdapters(
            userId: 'rx-1',
            claimEvents: () async {
              claimCount++;
              if (claimCount == 1) {
                await gate.future;
                return const [];
              }
              return const [];
            },
            releaseClaims: (_) async {},
            clearEvents: (_) async {},
            claimNotification: (_) async => true,
            releaseNotification: (_) async {},
            recordEventRpc: (_) async => const {},
          );

      final first = run();
      final second = run(); // queues trailing pass instead of silently dropping
      gate.complete();
      await Future.wait([first, second]);

      expect(claimCount, 2);
    });

    test('syncAllAlarmsToDevice executes trailing resync when invoked concurrently', () async {
      final gate = Completer<void>();
      final taskRepo = _DelayedTaskRepo(gate: gate);
      final eventRepo = _NoopEventRepo();

      final first = AlarmSyncService.syncAllAlarmsToDevice(
        userId: 'rx-1',
        taskRepo: taskRepo,
        eventRepo: eventRepo,
        notifyControllers: false,
        syncNativeAlarms: false,
      );
      final second = AlarmSyncService.syncAllAlarmsToDevice(
        userId: 'rx-1',
        taskRepo: taskRepo,
        eventRepo: eventRepo,
        notifyControllers: false,
        syncNativeAlarms: false,
      );

      gate.complete();
      await Future.wait([first, second]);

      expect(taskRepo.fetchCount, 2);
    });
  });

  group('TaskRepository server-side deleted_at filter', () {
    test('applies deleted_at=is.null before range pagination parameters', () async {
      Uri? capturedUri;
      final mockHttp = MockClient((request) async {
        capturedUri = request.url;
        return http.Response(jsonEncode([]), 200, headers: {
          'content-type': 'application/json',
        });
      });

      final client = SupabaseClient(
        'https://example.supabase.co',
        'test-anon-key',
        httpClient: mockHttp,
      );
      final repo = TaskRepository(supabase: client);
      await repo.getTasks('rx-1', forceRemote: true, pageSize: 50, page: 1);

      expect(capturedUri, isNotNull);
      expect(capturedUri!.queryParameters['deleted_at'], 'is.null');
      expect(capturedUri!.queryParameters['offset'], '50');
      expect(capturedUri!.queryParameters['limit'], '50');
      client.dispose();
    });
  });
}
