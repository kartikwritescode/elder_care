import 'package:flutter/foundation.dart';

@immutable
class TaskModel {
  final int? id;
  final String receiverId;
  final String title;
  final String? datetime;
  final bool alarmEnabled;
  final bool vibrate;
  final String repeatType;
  final List<String> repeatDays;
  final bool isCompleted;
  final List<String> completedDates;
  final String? createdAt;
  final String taskType;

  // Extended medication & server-sync fields (backward compatible with legacy rows)
  final String? dosage;
  final String? instructions;
  final String? localTime;
  final String? timezoneId;
  final int scheduleVersion;
  final int maxSnoozes;
  final int snoozeMinutes;
  final String? updatedAt;
  final String? deletedAt;

  const TaskModel({
    this.id,
    required this.receiverId,
    required this.title,
    this.datetime,
    this.alarmEnabled = false,
    this.vibrate = false,
    this.repeatType = 'none',
    this.repeatDays = const [],
    this.isCompleted = false,
    this.completedDates = const [],
    this.createdAt,
    this.taskType = 'normal',
    this.dosage,
    this.instructions,
    this.localTime,
    this.timezoneId,
    this.scheduleVersion = 1,
    this.maxSnoozes = 3,
    this.snoozeMinutes = 10,
    this.updatedAt,
    this.deletedAt,
  });

  bool isCompletedOnDate(String dayKey) {
    if (repeatType == 'none') return isCompleted;
    return completedDates.contains(dayKey);
  }

  /// Legacy-safe map containing only original columns (used as fallback if DB
  /// migration adding dosage/instructions/local_time is not yet applied).
  Map<String, dynamic> toLegacyMap() {
    return {
      if (id != null) 'id': id,
      'receiver_id': receiverId,
      'title': title,
      'datetime': datetime,
      'alarm_enabled': alarmEnabled,
      'vibrate': vibrate,
      'repeat_type': repeatType,
      'repeat_days': repeatDays,
      'is_completed': isCompleted,
      'completed_dates': completedDates,
      'created_at': createdAt,
      'task_type': taskType,
    };
  }

  Map<String, dynamic> toLegacyUpdateMap() {
    return {
      'title': title,
      'datetime': datetime,
      'alarm_enabled': alarmEnabled,
      'vibrate': vibrate,
      'repeat_type': repeatType,
      'repeat_days': repeatDays,
      'is_completed': isCompleted,
      'completed_dates': completedDates,
      'task_type': taskType,
    };
  }

  Map<String, dynamic> toMap() {
    return {
      ...toLegacyMap(),
      if (dosage != null && dosage!.trim().isNotEmpty) 'dosage': dosage!.trim(),
      if (instructions != null && instructions!.trim().isNotEmpty)
        'instructions': instructions!.trim(),
      if (localTime != null && localTime!.isNotEmpty) 'local_time': localTime,
      if (timezoneId != null && timezoneId!.isNotEmpty)
        'timezone_id': timezoneId,
      'max_snoozes': maxSnoozes,
      'snooze_minutes': snoozeMinutes,
    };
  }

  /// Full serialization map for local cache storage so sync metadata
  /// (`schedule_version`, `updated_at`, `deleted_at`) survives cache round-trips
  /// without sending server-managed columns on insert/update.
  Map<String, dynamic> toCacheMap() {
    return {
      ...toMap(),
      'schedule_version': scheduleVersion,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
    };
  }

  Map<String, dynamic> toUpdateMap() {
    return {
      ...toLegacyUpdateMap(),
      'dosage': (dosage != null && dosage!.trim().isNotEmpty)
          ? dosage!.trim()
          : null,
      'instructions': (instructions != null && instructions!.trim().isNotEmpty)
          ? instructions!.trim()
          : null,
      if (localTime != null && localTime!.isNotEmpty) 'local_time': localTime,
      if (timezoneId != null && timezoneId!.isNotEmpty)
        'timezone_id': timezoneId,
      'max_snoozes': maxSnoozes,
      'snooze_minutes': snoozeMinutes,
    };
  }

  factory TaskModel.fromMap(Map<String, dynamic> m) {
    List<String> parseStringList(dynamic raw) {
      if (raw is! List) return const [];
      return raw.map((e) => e.toString()).toList();
    }

    final rawDosage = m['dosage']?.toString().trim();
    final rawInstructions = m['instructions']?.toString().trim();
    return TaskModel(
      id: m['id'] is int
          ? m['id'] as int
          : (m['id'] is num
              ? (m['id'] as num).toInt()
              : int.tryParse(m['id']?.toString() ?? '')),
      receiverId: (m['receiver_id'] ?? '').toString(),
      title: (m['title'] ?? '').toString(),
      datetime: m['datetime']?.toString(),
      alarmEnabled: m['alarm_enabled'] is bool
          ? m['alarm_enabled'] as bool
          : m['alarm_enabled']?.toString().toLowerCase() == 'true',
      vibrate: m['vibrate'] == true,
      repeatType: (m['repeat_type'] ?? 'none').toString(),
      repeatDays: parseStringList(m['repeat_days']),
      isCompleted: m['is_completed'] == true,
      completedDates: parseStringList(m['completed_dates']),
      createdAt: m['created_at']?.toString(),
      taskType: (m['task_type'] ?? 'normal').toString(),
      dosage: (rawDosage == null || rawDosage.isEmpty || rawDosage == 'null')
          ? null
          : rawDosage,
      instructions: (rawInstructions == null ||
              rawInstructions.isEmpty ||
              rawInstructions == 'null')
          ? null
          : rawInstructions,
      localTime: m['local_time']?.toString(),
      timezoneId: m['timezone_id']?.toString(),
      scheduleVersion: (m['schedule_version'] as num?)?.toInt() ?? 1,
      maxSnoozes: (m['max_snoozes'] as num?)?.toInt() ?? 3,
      snoozeMinutes: (m['snooze_minutes'] as num?)?.toInt() ?? 10,
      updatedAt: m['updated_at']?.toString(),
      deletedAt: m['deleted_at']?.toString(),
    );
  }

  TaskModel copyWith({
    String? title,
    String? datetime,
    bool? alarmEnabled,
    bool? vibrate,
    String? repeatType,
    List<String>? repeatDays,
    bool? isCompleted,
    List<String>? completedDates,
    String? taskType,
    String? dosage,
    String? instructions,
    String? localTime,
    String? timezoneId,
    int? scheduleVersion,
    int? maxSnoozes,
    int? snoozeMinutes,
    String? updatedAt,
    String? deletedAt,
  }) {
    return TaskModel(
      id: id,
      receiverId: receiverId,
      title: title ?? this.title,
      datetime: datetime ?? this.datetime,
      alarmEnabled: alarmEnabled ?? this.alarmEnabled,
      vibrate: vibrate ?? this.vibrate,
      repeatType: repeatType ?? this.repeatType,
      repeatDays: repeatDays ?? this.repeatDays,
      isCompleted: isCompleted ?? this.isCompleted,
      completedDates: completedDates ?? this.completedDates,
      createdAt: createdAt,
      taskType: taskType ?? this.taskType,
      dosage: dosage ?? this.dosage,
      instructions: instructions ?? this.instructions,
      localTime: localTime ?? this.localTime,
      timezoneId: timezoneId ?? this.timezoneId,
      scheduleVersion: scheduleVersion ?? this.scheduleVersion,
      maxSnoozes: maxSnoozes ?? this.maxSnoozes,
      snoozeMinutes: snoozeMinutes ?? this.snoozeMinutes,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }
}
