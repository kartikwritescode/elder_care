import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/repositories/care_link_repository.dart';
import 'package:elder_care/core/repositories/chat_repository.dart';
import 'package:elder_care/core/repositories/dose_log_repository.dart';
import 'package:elder_care/core/repositories/geofence_repository.dart';
import 'package:elder_care/core/repositories/sos_repository.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/location_freshness_helper.dart';
import 'package:elder_care/core/services/repeat_schedule_helper.dart';
import 'package:elder_care/modules/care_receiver/services/receiver_sos_coordinator.dart';
import 'package:elder_care/modules/care_receiver/services/receiver_steps_service.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_vitals_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  group('RepeatScheduleHelper', () {
    test('handles none, tomorrow, daily, weekly, and custom rules consistently', () {
      final monday = DateTime(2026, 12, 21, 9, 0); // Monday
      final tuesday = DateTime(2026, 12, 22, 9, 0);
      final wednesday = DateTime(2026, 12, 23, 9, 0);
      final nextMonday = DateTime(2026, 12, 28, 9, 0);

      final oneShot = TaskModel(
        receiverId: 'rx-1',
        title: 'One shot',
        datetime: monday.toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'none',
      );
      expect(RepeatScheduleHelper.appearsOnDay(oneShot, monday), isTrue);
      expect(RepeatScheduleHelper.appearsOnDay(oneShot, tuesday), isFalse);

      final tomorrow = oneShot.copyWith(repeatType: 'tomorrow');
      expect(RepeatScheduleHelper.appearsOnDay(tomorrow, monday), isTrue);
      expect(RepeatScheduleHelper.appearsOnDay(tomorrow, tuesday), isTrue);
      expect(RepeatScheduleHelper.appearsOnDay(tomorrow, wednesday), isFalse);

      final daily = oneShot.copyWith(repeatType: 'daily', localTime: '07:30:00');
      expect(RepeatScheduleHelper.appearsOnDay(daily, wednesday), isTrue);
      final projected = RepeatScheduleHelper.resolveTimeOnDay(daily, wednesday);
      expect(projected, DateTime(2026, 12, 23, 7, 30));

      final weekly = oneShot.copyWith(repeatType: 'weekly');
      expect(RepeatScheduleHelper.appearsOnDay(weekly, tuesday), isFalse);
      expect(RepeatScheduleHelper.appearsOnDay(weekly, nextMonday), isTrue);

      final custom = oneShot.copyWith(repeatType: 'custom', repeatDays: const ['mon', 'wed']);
      expect(RepeatScheduleHelper.appearsOnDay(custom, tuesday), isFalse);
      expect(RepeatScheduleHelper.appearsOnDay(custom, wednesday), isTrue);

      final deleted = daily.copyWith(deletedAt: DateTime.now().toUtc().toIso8601String());
      expect(RepeatScheduleHelper.appearsOnDay(deleted, wednesday), isFalse);
      expect(RepeatScheduleHelper.computeNextTriggerTime(deleted, now: monday), isNull);
    });
  });

  group('LocationFreshnessHelper', () {
    test('classifies freshness and formats labels consistently', () {
      final now = DateTime(2026, 12, 25, 12, 0);
      expect(
        LocationFreshnessHelper.computeFreshness(null, now),
        LocationFreshness.unknown,
      );
      expect(
        LocationFreshnessHelper.computeFreshness(
          now.subtract(const Duration(minutes: 5)),
          now,
        ),
        LocationFreshness.fresh,
      );
      expect(
        LocationFreshnessHelper.computeFreshness(
          now.subtract(const Duration(minutes: 30)),
          now,
        ),
        LocationFreshness.stale,
      );
      expect(
        LocationFreshnessHelper.computeFreshness(
          now.subtract(const Duration(hours: 2)),
          now,
        ),
        LocationFreshness.outdated,
      );
      expect(
        LocationFreshnessHelper.formatCompactAge(null, now),
        'Sync',
      );
      expect(
        LocationFreshnessHelper.formatCompactAge(
          now.subtract(const Duration(minutes: 4)),
          now,
        ),
        '4m',
      );
      expect(
        LocationFreshnessHelper.formatLocationStatus(
          now.subtract(const Duration(minutes: 30)),
          now,
        ),
        'Location stale • 30m ago',
      );
      expect(
        LocationFreshnessHelper.formatLocationStatus(
          now.subtract(const Duration(hours: 2)),
          now,
        ),
        'Location outdated • 2h ago',
      );
    });
  });

  group('CaregiverVitalsController', () {
    test('picks newest row per vital, evaluates freshness, and caches snapshot', () async {
      final rows = [
        {'type': 'heart_rate', 'value': 80, 'timestamp': '2026-12-25T11:00:00Z'},
        {'type': 'heart_rate', 'value': 70, 'timestamp': '2026-12-25T10:00:00Z'},
        {'type': 'oxygen', 'value': 97, 'timestamp': '2026-12-25T10:30:00Z'},
      ];
      final picked = CaregiverVitalsController.pickLatestVitalPerType(rows);
      expect(picked['heart_rate']?['value'], 80);
      expect(picked['oxygen']?['value'], 97);
      expect(CaregiverVitalsController.parseNumericVital('74.5'), 74.5);

      final now = DateTime(2026, 12, 25, 12, 0);
      expect(
        CaregiverVitalsController.evaluateFreshness(
          now.subtract(const Duration(minutes: 5)),
          now,
        ).message,
        'Live',
      );
      expect(
        CaregiverVitalsController.evaluateFreshness(
          now.subtract(const Duration(minutes: 25)),
          now,
        ).isStale,
        isTrue,
      );

      await CaregiverVitalsController.saveCached(
        receiverId: 'rx-v',
        heartRate: '80',
        oxygen: '97',
        fallDetected: false,
        timestamp: now,
      );
      final cached = CaregiverVitalsController.loadCached('rx-v');
      expect(cached?['heart_rate'], '80');
      expect(cached?['oxygen'], '97');
    });
  });

  group('ReceiverSosCoordinator & ReceiverStepsService', () {
    test('prunes expired offline SOS items and caps queue size at 10', () async {
      final nowUtc = DateTime.utc(2026, 12, 25, 12, 0);
      final pruned = ReceiverSosCoordinator.pruneExpiredItems(
        [
          {'queued_at': nowUtc.subtract(const Duration(hours: 25)).toIso8601String()},
          {'queued_at': nowUtc.subtract(const Duration(hours: 2)).toIso8601String()},
        ],
        nowUtc: nowUtc,
      );
      expect(pruned.length, 1);

      final copy = ReceiverSosCoordinator.buildAlertCopy(
        senderName: 'Alice',
        hasLocation: true,
        usedLastKnown: true,
      );
      expect(copy.title, 'SOS from Alice');
      expect(copy.body, contains('cached location'));

      final coord = ReceiverSosCoordinator();
      for (var i = 0; i < 12; i++) {
        await coord.enqueueOfflineSos('rx-s', {'seq': i});
      }
      final pending = coord.loadPendingOfflineSos('rx-s');
      expect(pending.length, ReceiverSosCoordinator.maxOfflineSosQueue);
      expect(pending.first['seq'], 2);
      expect(pending.last['seq'], 11);
    });

    test('ReceiverStepsService handles dedup, prior day window, and cache state', () async {
      expect(
        ReceiverStepsService.shouldSyncSteps(
          steps: 1200,
          dateKey: '2026-12-25',
          lastSyncedSteps: 1200,
          lastSyncedDate: '2026-12-25',
        ),
        isFalse,
      );
      expect(
        ReceiverStepsService.shouldSyncSteps(
          steps: 1250,
          dateKey: '2026-12-25',
          lastSyncedSteps: 1200,
          lastSyncedDate: '2026-12-25',
        ),
        isTrue,
      );

      final win = ReceiverStepsService.buildPriorDayWindow('2026-12-24');
      expect(win?.start, DateTime(2026, 12, 24, 0, 0, 0));
      expect(win?.end.day, 24);
      expect(win?.end.hour, 23);
      expect(win?.end.minute, 59);

      final svc = ReceiverStepsService();
      await svc.saveSyncState('rx-steps', '2026-12-25', 2400);
      final state = svc.loadSyncState('rx-steps');
      expect(state.date, '2026-12-25');
      expect(state.steps, 2400);
    });
  });

  group('Thin repositories null-client guards', () {
    test('new repositories fail gracefully when Supabase is not injected', () async {
      expect(await CareLinkRepository().getLinkedReceiverIds('cg-1'), isEmpty);
      expect(await GeofenceRepository().fetchLatest('rx-1'), isNull);
      expect(
        await DoseLogRepository().fetchForDay(receiverId: 'rx-1', localDate: '2026-12-25'),
        isNull,
      );
      expect(await SosRepository().fetchUnhandled(['rx-1']), isEmpty);
      expect(
        await ChatRepository().resolveDirectChat(userA: 'a', userB: 'b'),
        isNull,
      );
    });
  });
}
