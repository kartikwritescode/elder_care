import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AlarmReadiness {
  final bool exactAlarmGranted;
  final bool fullScreenGranted;
  final bool notificationsGranted;
  final bool batteryOptExempt;
  final int alarmStreamVolume;
  final int alarmStreamMaxVolume;
  final bool dndBypassGranted;
  final int zenMode;
  final int persistedAlarmCount;
  final int pendingDoseEventCount;
  final String manufacturer;
  final String model;

  const AlarmReadiness({
    required this.exactAlarmGranted,
    required this.fullScreenGranted,
    required this.notificationsGranted,
    required this.batteryOptExempt,
    required this.alarmStreamVolume,
    required this.alarmStreamMaxVolume,
    required this.dndBypassGranted,
    required this.zenMode,
    required this.persistedAlarmCount,
    required this.pendingDoseEventCount,
    required this.manufacturer,
    required this.model,
  });

  bool get isAlarmMuted => alarmStreamVolume <= 0;

  bool get isHealthy =>
      exactAlarmGranted &&
      fullScreenGranted &&
      notificationsGranted &&
      batteryOptExempt &&
      !isAlarmMuted;

  List<String> get issues {
    final list = <String>[];
    if (!notificationsGranted) list.add('Notifications disabled');
    if (!exactAlarmGranted) list.add('Exact alarms not allowed');
    if (!fullScreenGranted) list.add('Full-screen lock alert blocked');
    if (!batteryOptExempt) list.add('Battery optimization active');
    if (isAlarmMuted) list.add('Alarm volume is muted (0)');
    return list;
  }

  factory AlarmReadiness.fromMap(Map<dynamic, dynamic> m) {
    return AlarmReadiness(
      exactAlarmGranted: m['exactAlarmGranted'] == true,
      fullScreenGranted: m['fullScreenGranted'] == true,
      notificationsGranted: m['notificationsGranted'] == true,
      batteryOptExempt: m['batteryOptExempt'] == true,
      alarmStreamVolume: (m['alarmStreamVolume'] as num?)?.toInt() ?? 0,
      alarmStreamMaxVolume: (m['alarmStreamMaxVolume'] as num?)?.toInt() ?? 15,
      dndBypassGranted: m['dndBypassGranted'] == true,
      zenMode: (m['zenMode'] as num?)?.toInt() ?? 1,
      persistedAlarmCount: (m['persistedAlarmCount'] as num?)?.toInt() ?? 0,
      pendingDoseEventCount: (m['pendingDoseEventCount'] as num?)?.toInt() ?? 0,
      manufacturer: (m['manufacturer'] ?? '').toString(),
      model: (m['model'] ?? '').toString(),
    );
  }
}

class NativeAlarmService {
  static const _channel = MethodChannel('eldercare/alarm');

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> schedule({
    required String alarmId,
    required DateTime dateTime,
    required String title,
    String? dosage,
    String? instructions,
    String repeatType = 'none',
    List<String> repeatDays = const [],
    int? localHour,
    int? localMinute,
    String? timezoneId,
    int? updatedAtMs,
    int maxSnoozes = 3,
    int snoozeMinutes = 10,
  }) async {
    if (!_isAndroid) return false;
    final res = await _channel.invokeMethod<dynamic>('scheduleAlarm', {
      'alarmId': alarmId,
      'triggerTime': dateTime.millisecondsSinceEpoch,
      'title': title,
      'dosage': dosage,
      'instructions': instructions,
      'repeatType': repeatType,
      'repeatDays': repeatDays,
      'localHour': localHour ?? dateTime.hour,
      'localMinute': localMinute ?? dateTime.minute,
      'timezoneId': timezoneId,
      'updatedAtMs': updatedAtMs,
      'maxSnoozes': maxSnoozes,
      'snoozeMinutes': snoozeMinutes,
    });
    return res != false;
  }

  static Future<Map<String, int>> syncScheduleSnapshot(
    List<Map<String, dynamic>> alarms,
  ) async {
    if (!_isAndroid) return const {};
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'syncScheduleSnapshot',
        {'alarms': alarms},
      );
      if (res == null) return const {};
      return res.map((k, v) => MapEntry(k.toString(), (v as num?)?.toInt() ?? 0));
    } catch (e) {
      debugPrint('NativeAlarmService.syncScheduleSnapshot error: $e');
      return const {};
    }
  }

  static Future<void> cancel(String alarmId) async {
    if (!_isAndroid) return;
    await _channel.invokeMethod('cancelAlarm', {
      'alarmId': alarmId,
    });
  }

  static Future<void> stopActiveAlarm({String? alarmId}) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('stopActiveAlarm', {
        if (alarmId != null) 'alarmId': alarmId,
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('NativeAlarmService.stopActiveAlarm error: $e');
      }
    }
  }

  static Future<bool> isAlarmActive({String? alarmId}) async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('isAlarmActive', {
        if (alarmId != null) 'alarmId': alarmId,
      });
      return res == true;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('NativeAlarmService.isAlarmActive error: $e');
      }
      return false;
    }
  }

  static Future<void> setForegroundSosActive(bool active) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('setForegroundSosActive', {
        'active': active,
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('NativeAlarmService.setForegroundSosActive error: $e');
      }
    }
  }

  static Future<List<String>> getPendingHandledSosIds() async {
    if (!_isAndroid) return const [];
    try {
      final result =
          await _channel.invokeMethod<List<dynamic>>('getPendingHandledSosIds');
      if (result == null) return const [];
      return result
          .map((e) => e?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
    } catch (e) {
      if (kDebugMode) {
        debugPrint('NativeAlarmService.getPendingHandledSosIds error: $e');
      }
      return const [];
    }
  }

  static Future<void> clearPendingHandledSosIds(List<String> ids) async {
    if (!_isAndroid || ids.isEmpty) return;
    try {
      await _channel.invokeMethod('clearPendingHandledSosIds', {
        'ids': ids,
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('NativeAlarmService.clearPendingHandledSosIds error: $e');
      }
    }
  }

  /// Cancels all scheduled native alarms and clears persisted alarm/ack state.
  static Future<void> clearAllAlarms() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod('clearAllAlarms');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('NativeAlarmService.clearAllAlarms error: $e');
      }
    }
  }

  static Future<bool> ensureNotificationChannels() async {
    if (!_isAndroid) return false;
    try {
      final res =
          await _channel.invokeMethod<bool>('ensureNotificationChannels');
      return res ?? false;
    } catch (e) {
      debugPrint('NativeAlarmService.ensureNotificationChannels error: $e');
      return false;
    }
  }

  static Future<AlarmReadiness?> getAlarmReadiness() async {
    if (!_isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('getAlarmReadiness');
      if (res == null) return null;
      return AlarmReadiness.fromMap(res);
    } catch (e) {
      debugPrint('NativeAlarmService.getAlarmReadiness error: $e');
      return null;
    }
  }

  static Future<void> checkBatteryOptimizations() async {
    if (!_isAndroid) return;
    await _channel.invokeMethod('checkBatteryOptimizations');
  }

  static Future<void> openExactAlarmSettings() async {
    if (!_isAndroid) return;
    await _channel.invokeMethod('openExactAlarmSettings');
  }

  static Future<void> openFullScreenIntentSettings() async {
    if (!_isAndroid) return;
    await _channel.invokeMethod('openFullScreenIntentSettings');
  }

  static Future<void> openNotificationSettings() async {
    if (!_isAndroid) return;
    await _channel.invokeMethod('openNotificationSettings');
  }

  static Future<void> openAlarmVolumeSettings() async {
    if (!_isAndroid) return;
    await _channel.invokeMethod('openAlarmVolumeSettings');
  }

  /// Atomically claims pending durable dose events not currently in-flight on another
  /// thread/isolate so native and Flutter never double-flush the same outbox item.
  static Future<List<Map<String, dynamic>>> claimPendingDoseEvents({
    int leaseMs = 30000,
  }) async {
    if (!_isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>(
        'claimPendingDoseEvents',
        {'leaseMs': leaseMs},
      );
      if (res == null) return const [];
      return res
          .whereType<Map<dynamic, dynamic>>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      debugPrint('NativeAlarmService.claimPendingDoseEvents error: $e');
      return const [];
    }
  }

  static Future<void> releaseDoseEventClaims(List<String> clientEventIds) async {
    if (!_isAndroid || clientEventIds.isEmpty) return;
    try {
      await _channel.invokeMethod('releaseDoseEventClaims', {
        'clientEventIds': clientEventIds,
      });
    } catch (e) {
      debugPrint('NativeAlarmService.releaseDoseEventClaims error: $e');
    }
  }

  /// Atomically reserves sending a Caregiver FCM push for [clientEventId].
  /// Returns `false` if already sent/reserved for this event ID.
  static Future<bool> tryClaimDoseNotification(String clientEventId) async {
    if (!_isAndroid || clientEventId.isEmpty) return true;
    try {
      final res = await _channel.invokeMethod<bool>(
        'tryClaimDoseNotification',
        {'clientEventId': clientEventId},
      );
      return res ?? true;
    } catch (e) {
      debugPrint('NativeAlarmService.tryClaimDoseNotification error: $e');
      return true;
    }
  }

  static Future<void> releaseDoseNotificationClaim(String clientEventId) async {
    if (!_isAndroid || clientEventId.isEmpty) return;
    try {
      await _channel.invokeMethod('releaseDoseNotificationClaim', {
        'clientEventId': clientEventId,
      });
    } catch (e) {
      debugPrint('NativeAlarmService.releaseDoseNotificationClaim error: $e');
    }
  }

  /// Returns durable dose events (`taken`, `snoozed`, `dismissed`, `missed`)
  /// recorded natively that have not yet been confirmed on Supabase.
  static Future<List<Map<String, dynamic>>> getPendingDoseEvents() async {
    if (!_isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('getPendingDoseEvents');
      if (res == null) return const [];
      return res
          .whereType<Map<dynamic, dynamic>>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      debugPrint('NativeAlarmService.getPendingDoseEvents error: $e');
      return const [];
    }
  }

  static Future<void> clearPendingDoseEvents(List<String> clientEventIds) async {
    if (!_isAndroid || clientEventIds.isEmpty) return;
    try {
      await _channel.invokeMethod('clearPendingDoseEvents', {
        'clientEventIds': clientEventIds,
      });
    } catch (e) {
      debugPrint('NativeAlarmService.clearPendingDoseEvents error: $e');
    }
  }

  /// Legacy compatibility helper.
  static Future<List<String>> getPendingTakenAlarmIds() async {
    if (!_isAndroid) return const [];
    try {
      final result =
          await _channel.invokeMethod<List<dynamic>>('getPendingTakenAlarmIds');
      if (result == null) return const [];
      return result
          .map((e) => e?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
    } catch (e) {
      debugPrint('NativeAlarmService.getPendingTakenAlarmIds error: $e');
      return const [];
    }
  }

  static Future<void> clearPendingTakenAlarmIds(List<String> ids) async {
    if (!_isAndroid || ids.isEmpty) return;
    try {
      await _channel.invokeMethod('clearPendingTakenAlarmIds', {
        'ids': ids,
      });
    } catch (e) {
      debugPrint('NativeAlarmService.clearPendingTakenAlarmIds error: $e');
    }
  }
}
