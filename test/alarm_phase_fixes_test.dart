import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/services/alarm_sync_service.dart';
import 'package:elder_care/core/services/native_alarm_service.dart';
import 'package:elder_care/core/services/notification_service.dart';
import 'package:elder_care/modules/caregiver/widgets/alarm_health_dose_card.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TaskModel extended medication fields', () {
    test('serializes and parses dosage, instructions, localTime, and snooze limits', () {
      const model = TaskModel(
        id: 12,
        receiverId: 'rx-1',
        title: 'Metformin',
        datetime: '2026-12-21T02:30:00.000Z',
        alarmEnabled: true,
        taskType: 'medicine',
        repeatType: 'daily',
        dosage: '500mg',
        instructions: 'After breakfast',
        localTime: '08:00:00',
        timezoneId: 'Asia/Kolkata',
        maxSnoozes: 2,
        snoozeMinutes: 5,
      );

      final map = model.toMap();
      expect(map['dosage'], '500mg');
      expect(map['instructions'], 'After breakfast');
      expect(map['local_time'], '08:00:00');
      expect(map['max_snoozes'], 2);
      expect(map['snooze_minutes'], 5);

      // Legacy map excludes new columns for pre-migration compatibility.
      final legacy = model.toLegacyMap();
      expect(legacy.containsKey('dosage'), false);
      expect(legacy.containsKey('instructions'), false);

      final parsed = TaskModel.fromMap(map);
      expect(parsed.dosage, '500mg');
      expect(parsed.instructions, 'After breakfast');
      expect(parsed.maxSnoozes, 2);
      expect(parsed.snoozeMinutes, 5);
    });

    test('treats literal "null" dosage/instructions as null', () {
      final parsed = TaskModel.fromMap({
        'id': 1,
        'receiver_id': 'rx-1',
        'title': 'Aspirin',
        'dosage': 'null',
        'instructions': '   ',
      });
      expect(parsed.dosage, isNull);
      expect(parsed.instructions, isNull);
    });

    test('isCompletedOnDate respects repeating vs one-time tasks', () {
      const repeating = TaskModel(
        id: 1,
        receiverId: 'rx-1',
        title: 'Evening Pill',
        repeatType: 'daily',
        isCompleted: false,
        completedDates: ['2026-12-20'],
      );
      expect(repeating.isCompletedOnDate('2026-12-20'), true);
      expect(repeating.isCompletedOnDate('2026-12-21'), false);

      const oneTime = TaskModel(
        id: 2,
        receiverId: 'rx-1',
        title: 'Clinic call',
        repeatType: 'none',
        isCompleted: true,
      );
      expect(oneTime.isCompletedOnDate('2026-12-21'), true);
    });
  });

  group('AlarmSyncService', () {
    test('normalizeRootId strips nested legacy and colon snooze prefixes', () {
      expect(AlarmSyncService.normalizeRootId('42'), '42');
      expect(AlarmSyncService.normalizeRootId('snooze_42'), '42');
      expect(AlarmSyncService.normalizeRootId('snooze_snooze_42'), '42');
      expect(AlarmSyncService.normalizeRootId('snooze:42'), '42');
    });

    test('computeNextTriggerTime advances daily, weekly, custom, and tomorrow cleanly', () {
      final now = DateTime(2026, 12, 21, 10, 0); // Monday

      final dailyPast = TaskModel(
        id: 1,
        receiverId: 'rx-1',
        title: 'Daily Med',
        datetime: DateTime(2026, 12, 20, 8, 30).toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'daily',
        localTime: '08:30:00',
      );
      final nextDaily = AlarmSyncService.computeNextTriggerTime(dailyPast, now: now);
      expect(nextDaily, DateTime(2026, 12, 22, 8, 30));

      final weeklyPast = TaskModel(
        id: 2,
        receiverId: 'rx-1',
        title: 'Weekly Med',
        datetime: DateTime(2026, 12, 14, 9, 0).toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'weekly',
        localTime: '09:00:00',
      );
      final nextWeekly = AlarmSyncService.computeNextTriggerTime(weeklyPast, now: now);
      expect(nextWeekly, DateTime(2026, 12, 28, 9, 0));

      final custom = TaskModel(
        id: 3,
        receiverId: 'rx-1',
        title: 'Custom Med',
        datetime: DateTime(2026, 12, 21, 8, 0).toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'custom',
        repeatDays: const ['Mon', 'Wed', 'Fri'],
        localTime: '08:00:00',
      );
      final nextCustom = AlarmSyncService.computeNextTriggerTime(custom, now: now);
      expect(nextCustom, DateTime(2026, 12, 23, 8, 0)); // Wednesday

      final tomorrowDay1Passed = TaskModel(
        id: 4,
        receiverId: 'rx-1',
        title: 'Tomorrow Med',
        datetime: DateTime(2026, 12, 21, 8, 0).toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'tomorrow',
        localTime: '08:00:00',
      );
      final nextTomorrow = AlarmSyncService.computeNextTriggerTime(tomorrowDay1Passed, now: now);
      expect(nextTomorrow, DateTime(2026, 12, 22, 8, 0));

      final expiredOneTime = TaskModel(
        id: 5,
        receiverId: 'rx-1',
        title: 'Past One-time',
        datetime: DateTime(2026, 12, 21, 8, 0).toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'none',
      );
      expect(AlarmSyncService.computeNextTriggerTime(expiredOneTime, now: now), isNull);
    });
  });

  group('BUG-04, BUG-07, BUG-11, BUG-13 regression tests', () {
    test('BUG-04: expired one-time and expired tomorrow tasks return null trigger', () {
      final now = DateTime(2026, 12, 23, 18, 0);
      final oldOneTime = TaskModel(
        id: 101,
        receiverId: 'rx-1',
        title: 'June Med',
        datetime: DateTime(2026, 6, 15, 9, 0).toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'none',
      );
      expect(AlarmSyncService.computeNextTriggerTime(oldOneTime, now: now), isNull);

      final oldTomorrow = TaskModel(
        id: 102,
        receiverId: 'rx-1',
        title: 'July Tomorrow Med',
        datetime: DateTime(2026, 7, 1, 9, 0).toUtc().toIso8601String(),
        alarmEnabled: true,
        repeatType: 'tomorrow',
      );
      expect(AlarmSyncService.computeNextTriggerTime(oldTomorrow, now: now), isNull);
    });

    test('BUG-07: duplicate client_event_id outbox flush sends exactly 1 notification', () async {
      final inFlight = <String>{};
      final sentNotifs = <String>{};
      final outbox = <Map<String, dynamic>>[
        {
          'client_event_id': 'evt-dup-1',
          'root_task_id': '326',
          'action': 'taken',
          'title': 'Aspirin',
          'scheduled_for_ms': DateTime(2026, 12, 23, 18, 0).millisecondsSinceEpoch,
          'acted_at_ms': DateTime(2026, 12, 23, 18, 1).millisecondsSinceEpoch,
          'local_date': '2026-12-23',
          'snooze_count': 0,
        },
      ];
      int notificationSendCount = 0;
      int rpcCallCount = 0;

      Future<bool> runFlusher({required bool simulateDuplicateRpc}) {
        return AlarmSyncService.flushPendingDoseEventsWithAdapters(
          userId: 'rx-1',
          claimEvents: () async {
            final claimed = <Map<String, dynamic>>[];
            for (final e in outbox) {
              final eid = e['client_event_id'].toString();
              if (inFlight.add(eid)) claimed.add(e);
            }
            return claimed;
          },
          releaseClaims: (ids) async => inFlight.removeAll(ids),
          clearEvents: (ids) async {
            outbox.removeWhere((e) => ids.contains(e['client_event_id'].toString()));
            inFlight.removeAll(ids);
          },
          claimNotification: (eid) async => sentNotifs.add(eid),
          releaseNotification: (eid) async => sentNotifs.remove(eid),
          getCaregiverId: () async => 'cg-1',
          sendOutcomeNotification: ({
            required caregiverId,
            required title,
            required action,
            required alarmId,
            required snoozeCount,
            required clientEventId,
          }) async {
            notificationSendCount++;
            return true;
          },
          recordEventRpc: (params) async {
            rpcCallCount++;
            if (simulateDuplicateRpc) {
              return {'duplicate': true, 'inserted': false};
            }
            return {'inserted': true, 'duplicate': false};
          },
        );
      }

      // 1st flush claims evt-dup-1 and sends exactly 1 notification.
      await runFlusher(simulateDuplicateRpc: false);
      expect(rpcCallCount, 1);
      expect(notificationSendCount, 1);
      expect(outbox, isEmpty);

      // Re-enqueue same client_event_id (simulating crash replay / concurrent native flush).
      outbox.add({
        'client_event_id': 'evt-dup-1',
        'root_task_id': '326',
        'action': 'taken',
        'title': 'Aspirin',
        'scheduled_for_ms': DateTime(2026, 12, 23, 18, 0).millisecondsSinceEpoch,
        'acted_at_ms': DateTime(2026, 12, 23, 18, 1).millisecondsSinceEpoch,
        'local_date': '2026-12-23',
        'snooze_count': 0,
      });

      // 2nd flush hits duplicate RPC flag AND sentNotifs guard -> still exactly 1 notification total.
      await runFlusher(simulateDuplicateRpc: true);
      expect(notificationSendCount, 1);
      expect(outbox, isEmpty);

      // Even if server didn't return duplicate flag, persisted sentNotifs guard blocks 2nd push.
      outbox.add({
        'client_event_id': 'evt-dup-1',
        'root_task_id': '326',
        'action': 'taken',
        'title': 'Aspirin',
        'scheduled_for_ms': DateTime(2026, 12, 23, 18, 0).millisecondsSinceEpoch,
        'acted_at_ms': DateTime(2026, 12, 23, 18, 1).millisecondsSinceEpoch,
        'local_date': '2026-12-23',
        'snooze_count': 0,
      });
      await runFlusher(simulateDuplicateRpc: false);
      expect(notificationSendCount, 1);
    });

    test('BUG-07: concurrent in-flight claim prevents second flusher from running RPC', () async {
      final inFlight = <String>{'evt-locked'};
      int rpcCalls = 0;
      int notifCalls = 0;

      final res = await AlarmSyncService.flushPendingDoseEventsWithAdapters(
        userId: 'rx-1',
        claimEvents: () async =>
            inFlight.contains('evt-locked') ? const [] : const [{'client_event_id': 'evt-locked'}],
        releaseClaims: (_) async {},
        clearEvents: (_) async {},
        claimNotification: (_) async => true,
        releaseNotification: (_) async {},
        getCaregiverId: () async => 'cg-1',
        sendOutcomeNotification: ({
          required caregiverId,
          required title,
          required action,
          required alarmId,
          required snoozeCount,
          required clientEventId,
        }) async {
          notifCalls++;
          return true;
        },
        recordEventRpc: (_) async {
          rpcCalls++;
          return {};
        },
      );

      expect(res, false);
      expect(rpcCalls, 0);
      expect(notifCalls, 0);
    });

    test('BUG-11: shouldSkipSyncSchedules deduplicates burst pushes within window', () {
      NotificationService.resetSyncDedupState();
      final t0 = DateTime(2026, 12, 23, 18, 0, 0);
      final payload = {'type': 'sync_schedules', 'task_id': '326', 'min_version': '1000'};

      expect(NotificationService.shouldSkipSyncSchedules(payload, now: t0), false);
      expect(
        NotificationService.shouldSkipSyncSchedules(payload, now: t0.add(const Duration(seconds: 2))),
        true,
      );
      expect(
        NotificationService.shouldSkipSyncSchedules(payload, now: t0.add(const Duration(seconds: 15))),
        false,
      );
    });

    test('BUG-13: Pending count combines dose_logs with unacted today alarms', () {
      final now = DateTime(2026, 12, 23, 18, 0); // Wednesday
      final todayTasks = [
        // Logged as taken in dose_logs -> must NOT also count as Pending
        TaskModel(
          id: 1,
          receiverId: 'rx-1',
          title: 'Morning Med',
          datetime: DateTime(2026, 12, 23, 8, 0).toUtc().toIso8601String(),
          alarmEnabled: true,
          repeatType: 'none',
        ),
        // Newly added today, no dose_logs row yet -> counts as Pending
        TaskModel(
          id: 2,
          receiverId: 'rx-1',
          title: 'Evening Med',
          datetime: DateTime(2026, 12, 23, 19, 0).toUtc().toIso8601String(),
          alarmEnabled: true,
          repeatType: 'none',
        ),
        // Daily repeating, no dose_logs row yet -> counts as Pending
        TaskModel(
          id: 3,
          receiverId: 'rx-1',
          title: 'Daily Vitamin',
          datetime: DateTime(2026, 12, 1, 20, 0).toUtc().toIso8601String(),
          alarmEnabled: true,
          repeatType: 'daily',
        ),
        // Custom Mon/Wed/Fri (today is Wed) -> counts as Pending
        TaskModel(
          id: 4,
          receiverId: 'rx-1',
          title: 'MWF Pill',
          datetime: DateTime(2026, 12, 1, 21, 0).toUtc().toIso8601String(),
          alarmEnabled: true,
          repeatType: 'custom',
          repeatDays: const ['Mon', 'Wed', 'Fri'],
        ),
        // Ancient Jun 2026 one-time task -> must NOT count as Pending
        TaskModel(
          id: 5,
          receiverId: 'rx-1',
          title: 'Old June Task',
          datetime: DateTime(2026, 6, 10, 9, 0).toUtc().toIso8601String(),
          alarmEnabled: true,
          repeatType: 'none',
        ),
        // Tomorrow one-time task -> must NOT count as Pending today
        TaskModel(
          id: 6,
          receiverId: 'rx-1',
          title: 'Tomorrow Task',
          datetime: DateTime(2026, 12, 24, 9, 0).toUtc().toIso8601String(),
          alarmEnabled: true,
          repeatType: 'none',
        ),
        // Alarm disabled -> must NOT count
        TaskModel(
          id: 7,
          receiverId: 'rx-1',
          title: 'No Alarm Task',
          datetime: DateTime(2026, 12, 23, 22, 0).toUtc().toIso8601String(),
          alarmEnabled: false,
          repeatType: 'none',
        ),
      ];

      final counts = AlarmHealthDoseCard.computeTodayDoseCounts(
        doseLogRows: const [
          {'task_id': 1, 'status': 'taken'},
          {'task_id': 8, 'status': 'snoozed'},
          {'task_id': 9, 'status': 'missed'},
          {'task_id': 10, 'status': 'scheduled'},
        ],
        tasks: todayTasks,
        receiverId: 'rx-1',
        now: now,
        usedDoseLogs: true,
      );

      expect(counts.taken, 1);
      expect(counts.snoozed, 1);
      expect(counts.missed, 1);
      // task 10 ('scheduled') + tasks 2, 3, 4 (unacted today) = 4
      expect(counts.pending, 4);
    });
  });

  group('AlarmReadiness', () {
    test('flags muted volume and missing permissions accurately', () {
      final readiness = AlarmReadiness.fromMap({
        'exactAlarmGranted': false,
        'fullScreenGranted': false,
        'notificationsGranted': true,
        'batteryOptExempt': false,
        'alarmStreamVolume': 0,
        'alarmStreamMaxVolume': 15,
        'dndBypassGranted': false,
        'zenMode': 1,
        'persistedAlarmCount': 2,
        'pendingDoseEventCount': 1,
        'manufacturer': 'vivo',
        'model': 'V2334',
      });

      expect(readiness.isHealthy, false);
      expect(readiness.isAlarmMuted, true);
      expect(readiness.issues.length, 4);
    });
  });
}
