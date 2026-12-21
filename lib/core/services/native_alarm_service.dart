import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class NativeAlarmService {
  static const _channel = MethodChannel('eldercare/alarm');

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<void> schedule({
    required String alarmId,
    required DateTime dateTime,
    required String title,
    String? instructions,
    String repeatType = 'none',
    List<String> repeatDays = const [],
  }) async {
    await _channel.invokeMethod('scheduleAlarm', {
      'alarmId': alarmId,
      'triggerTime': dateTime.millisecondsSinceEpoch,
      'title': title,
      'instructions': instructions,
      'repeatType': repeatType,
      'repeatDays': repeatDays,
    });
  }

  static Future<void> cancel(String alarmId) async {
    await _channel.invokeMethod('cancelAlarm', {
      'alarmId': alarmId,
    });
  }

  /// Cancels all scheduled native alarms and clears persisted alarm/ack state
  /// (called on logout/account switch to prevent cross-account alarm leaks, F-002).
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

  static Future<void> checkBatteryOptimizations() async {
    await _channel.invokeMethod('checkBatteryOptimizations');
  }

  /// Returns alarm IDs marked as "TAKE NOW" on the native AlarmActivity
  /// that have not yet been confirmed in Supabase.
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

  /// Clears only the specified alarm IDs from `pending_taken_ids` after
  /// their Supabase updates have succeeded.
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
