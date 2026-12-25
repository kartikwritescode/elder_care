import '../models/task_model.dart';

/// Single source of truth for repeating task/medication schedule calculations.
///
/// Shared by `AlarmSyncService`, `ScheduleController`, `ReceiverNotificationsScreen`,
/// and `AlarmHealthDoseCard` to eliminate duplicated weekday/repeat logic.
class RepeatScheduleHelper {
  RepeatScheduleHelper._();

  static const List<String> weekdayKeys = [
    'mon',
    'tue',
    'wed',
    'thu',
    'fri',
    'sat',
    'sun',
  ];

  static const Set<String> weekdaySet = {
    'mon',
    'tue',
    'wed',
    'thu',
    'fri',
    'sat',
    'sun',
  };

  /// Maps Dart `DateTime.weekday` (1 = Monday .. 7 = Sunday) to 3-letter key.
  static String weekdayKey(int weekday) => weekdayKeys[weekday - 1];

  /// Parses [task.datetime] into local wall-clock time, returning `null` if invalid/empty.
  static DateTime? parseBaseTime(TaskModel task) {
    final raw = task.datetime;
    if (raw == null || raw.isEmpty) return null;
    try {
      return DateTime.parse(raw).toLocal();
    } catch (_) {
      return null;
    }
  }

  /// Resolves the task's local `(hour, minute)`, preferring `task.localTime`
  /// when present and valid, otherwise falling back to [base].
  static ({int hour, int minute}) resolveHourMinute(
    TaskModel task,
    DateTime base,
  ) {
    int hour = base.hour;
    int minute = base.minute;
    final rawLocal = task.localTime;
    if (rawLocal != null && rawLocal.isNotEmpty) {
      final parts = rawLocal.split(':');
      final parsedH = parts.isNotEmpty ? int.tryParse(parts[0]) : null;
      final parsedM = parts.length > 1 ? int.tryParse(parts[1]) : null;
      if (parsedH != null && parsedM != null) {
        hour = parsedH.clamp(0, 23);
        minute = parsedM.clamp(0, 59);
      }
    }
    return (hour: hour, minute: minute);
  }

  /// Returns whether [task] has a scheduled occurrence on local calendar day [day].
  ///
  /// When [requireAlarmEnabled] is `true`, non-alarm tasks return `false`.
  /// When [allowUnknownAsOneShot] is `true`, unrecognized repeat types fall back
  /// to matching `startDay == targetDay` (preserving legacy notification screen behavior).
  static bool appearsOnDay(
    TaskModel task,
    DateTime day, {
    bool requireAlarmEnabled = false,
    bool allowUnknownAsOneShot = false,
  }) {
    if (task.deletedAt != null) return false;
    if (requireAlarmEnabled && !task.alarmEnabled) return false;

    final targetDay = DateTime(day.year, day.month, day.day);
    final base = parseBaseTime(task);
    if (base == null) return false;

    final startDay = DateTime(base.year, base.month, base.day);
    if (targetDay.isBefore(startDay)) return false;

    switch (task.repeatType.toLowerCase().trim()) {
      case 'none':
        return startDay == targetDay;
      case 'tomorrow':
        final diff = targetDay.difference(startDay).inDays;
        return diff == 0 || diff == 1;
      case 'daily':
        return true;
      case 'weekly':
        return startDay.weekday == targetDay.weekday;
      case 'custom':
        final key = weekdayKey(targetDay.weekday);
        return task.repeatDays
            .map((d) => d.toLowerCase().trim())
            .where(weekdaySet.contains)
            .contains(key);
      default:
        return allowUnknownAsOneShot ? startDay == targetDay : false;
    }
  }

  /// Projects [task]'s scheduled local [DateTime] onto [day]'s calendar date
  /// if it appears on [day]; otherwise returns `null`.
  static DateTime? resolveTimeOnDay(
    TaskModel task,
    DateTime day, {
    bool requireAlarmEnabled = false,
    bool allowUnknownAsOneShot = false,
  }) {
    if (!appearsOnDay(
      task,
      day,
      requireAlarmEnabled: requireAlarmEnabled,
      allowUnknownAsOneShot: allowUnknownAsOneShot,
    )) {
      return null;
    }
    final base = parseBaseTime(task);
    if (base == null) return null;
    final hm = resolveHourMinute(task, base);
    return DateTime(day.year, day.month, day.day, hm.hour, hm.minute);
  }

  /// Computes the next valid trigger time for [task] in local wall-clock time.
  /// Returns `null` for disabled, deleted, expired one-time, or invalid custom tasks.
  static DateTime? computeNextTriggerTime(
    TaskModel task, {
    DateTime? now,
    Duration pastGrace = const Duration(minutes: 5),
  }) {
    if (!task.alarmEnabled || task.deletedAt != null) return null;
    if (task.repeatType == 'none' && task.isCompleted) return null;

    final base = parseBaseTime(task);
    if (base == null) return null;

    final hm = resolveHourMinute(task, base);
    final current = now ?? DateTime.now();
    final minAllowed = current.subtract(pastGrace);
    var candidate = DateTime(base.year, base.month, base.day, hm.hour, hm.minute);

    switch (task.repeatType.toLowerCase().trim()) {
      case 'none':
        return candidate.isBefore(minAllowed) ? null : candidate;

      case 'tomorrow':
        if (!candidate.isBefore(minAllowed)) return candidate;
        final day2 = DateTime(base.year, base.month, base.day + 1, hm.hour, hm.minute);
        return day2.isBefore(minAllowed) ? null : day2;

      case 'daily':
        var guard = 0;
        while (!candidate.isAfter(current) && guard < 370) {
          candidate = DateTime(
            candidate.year,
            candidate.month,
            candidate.day + 1,
            hm.hour,
            hm.minute,
          );
          guard++;
        }
        return candidate.isAfter(current) ? candidate : null;

      case 'weekly':
        var guard = 0;
        while (!candidate.isAfter(current) && guard < 60) {
          candidate = DateTime(
            candidate.year,
            candidate.month,
            candidate.day + 7,
            hm.hour,
            hm.minute,
          );
          guard++;
        }
        return candidate.isAfter(current) ? candidate : null;

      case 'custom':
        final allowed = task.repeatDays
            .map((d) => d.toLowerCase().trim())
            .where(weekdaySet.contains)
            .toSet();
        if (allowed.isEmpty) return null;
        var guard = 0;
        while ((!candidate.isAfter(current) ||
                !allowed.contains(weekdayKey(candidate.weekday))) &&
            guard < 370) {
          candidate = DateTime(
            candidate.year,
            candidate.month,
            candidate.day + 1,
            hm.hour,
            hm.minute,
          );
          guard++;
        }
        return guard < 370 && candidate.isAfter(current) ? candidate : null;

      default:
        return null;
    }
  }
}
