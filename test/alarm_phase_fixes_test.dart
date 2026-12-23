import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/services/alarm_sync_service.dart';
import 'package:elder_care/core/services/native_alarm_service.dart';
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
