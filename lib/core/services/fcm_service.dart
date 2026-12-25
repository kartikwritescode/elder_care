import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Structured outcome returned by [FcmService] calls so callers can handle
/// delivery failures explicitly instead of silently ignoring errors (EL-029).
class FcmSendResult {
  final bool success;
  final int? statusCode;
  final String? error;

  const FcmSendResult({
    required this.success,
    this.statusCode,
    this.error,
  });

  const FcmSendResult.ok({this.statusCode = 200})
      : success = true,
        error = null;

  const FcmSendResult.failure({
    this.statusCode,
    required this.error,
  }) : success = false;

  bool get isFailure => !success;

  @override
  String toString() => success
      ? 'FcmSendResult(success: true, statusCode: $statusCode)'
      : 'FcmSendResult(success: false, statusCode: $statusCode, error: $error)';
}

class FcmService {
  static const Duration _timeout = Duration(seconds: 15);
  static final _supabase = Supabase.instance.client;

  /// Sends a native alarm command to the linked receiver device.
  static Future<FcmSendResult> sendRemoteAlarm({
    required String receiverId,
    required String alarmId,
    required DateTime time,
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
    bool isCancel = false,
  }) async {
    return _invoke(
      receiverId: receiverId,
      data: {
        'type': isCancel ? 'cancel_alarm' : 'schedule_alarm',
        'alarm_id': alarmId,
        'receiver_id': receiverId,
        'alarm_time': time.millisecondsSinceEpoch.toString(),
        'title': title,
        if (dosage != null && dosage.trim().isNotEmpty) 'dosage': dosage.trim(),
        if (instructions != null && instructions.trim().isNotEmpty)
          'instructions': instructions.trim(),
        'repeat_type': repeatType,
        'repeat_days': jsonEncode(repeatDays),
        'local_hour': (localHour ?? time.hour).toString(),
        'local_minute': (localMinute ?? time.minute).toString(),
        if (timezoneId != null && timezoneId.isNotEmpty)
          'timezone_id': timezoneId,
        'updated_at_ms':
            (updatedAtMs ?? DateTime.now().millisecondsSinceEpoch).toString(),
        'max_snoozes': maxSnoozes.toString(),
        'snooze_minutes': snoozeMinutes.toString(),
        'click_action': 'FLUTTER_NOTIFICATION_CLICK',
      },
    );
  }

  /// Sends a data-only wake-up hint prompting the receiver to pull the
  /// authoritative schedule from Supabase (source of truth).
  static Future<FcmSendResult> sendScheduleSync({
    required String receiverId,
    String? taskId,
    int? minVersion,
  }) async {
    return _invoke(
      receiverId: receiverId,
      data: {
        'type': 'sync_schedules',
        'receiver_id': receiverId,
        if (taskId != null && taskId.isNotEmpty) 'task_id': taskId,
        if (minVersion != null) 'min_version': minVersion.toString(),
        'updated_at_ms': DateTime.now().millisecondsSinceEpoch.toString(),
      },
    );
  }

  /// Sends a silent data-only command to synchronize a native geofence on the receiver device.
  static Future<FcmSendResult> sendGeofenceSync({
    required String receiverId,
    required String geofenceId,
    required double latitude,
    required double longitude,
    required int radius,
    int? updatedAtMs,
    String? caregiverId,
  }) async {
    return _invoke(
      receiverId: receiverId,
      data: {
        'type': 'sync_geofence',
        'geofence_id': geofenceId,
        'receiver_id': receiverId,
        'latitude': latitude.toString(),
        'longitude': longitude.toString(),
        'radius': radius.toString(),
        'updated_at_ms':
            (updatedAtMs ?? DateTime.now().millisecondsSinceEpoch).toString(),
        if (caregiverId != null && caregiverId.isNotEmpty)
          'caregiver_id': caregiverId,
      },
    );
  }

  /// Sends a silent data-only command to remove the native geofence on the receiver device.
  static Future<FcmSendResult> sendGeofenceRemove({
    required String receiverId,
  }) async {
    return _invoke(
      receiverId: receiverId,
      data: {
        'type': 'remove_geofence',
        'receiver_id': receiverId,
      },
    );
  }

  /// Sends a standard notification.
  static Future<FcmSendResult> sendNotification({
    required String receiverId,
    required String title,
    required String body,
    String type = 'general',
    Map<String, String>? extraData,
  }) async {
    return _invoke(
      receiverId: receiverId,
      data: {
        'type': type,
        'title': title,
        'body': body,
        ...?extraData,
      },
      notification: {
        'title': title,
        'body': body,
      },
    );
  }

  static Future<FcmSendResult> _invoke({
    required String receiverId,
    required Map<String, String> data,
    Map<String, String>? notification,
  }) async {
    try {
      final response = await _supabase.functions.invoke(
        'send-fcm',
        body: {
          'receiverId': receiverId,
          'data': data,
          if (notification != null) 'notification': notification,
        },
      ).timeout(_timeout);

      if (response.status >= 200 && response.status < 300) {
        debugPrint("FCM sent to $receiverId (${data['type']})");
        return FcmSendResult.ok(statusCode: response.status);
      }

      final errorMessage = _extractErrorMessage(response.data) ??
          'FCM Edge Function returned HTTP ${response.status}';
      debugPrint("FCM Edge Function error (${response.status}): $errorMessage");
      return FcmSendResult.failure(
        statusCode: response.status,
        error: errorMessage,
      );
    } on FunctionException catch (e) {
      final errorMessage = _extractErrorMessage(e.details) ??
          e.reasonPhrase ??
          'FCM Edge Function failed (HTTP ${e.status})';
      debugPrint("FCM FunctionException (${e.status}): $errorMessage");
      return FcmSendResult.failure(
        statusCode: e.status,
        error: errorMessage,
      );
    } catch (e) {
      debugPrint("FCM Send Error: $e");
      return FcmSendResult.failure(error: e.toString());
    }
  }

  static String? _extractErrorMessage(dynamic data) {
    if (data is Map) {
      final err = data['error'] ?? data['message'];
      if (err is String && err.trim().isNotEmpty) return err.trim();
    } else if (data is String && data.trim().isNotEmpty) {
      return data.trim();
    }
    return null;
  }
}
