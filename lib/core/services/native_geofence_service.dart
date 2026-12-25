import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class NativeGeofenceResult {
  final String status;
  final String? message;

  const NativeGeofenceResult({required this.status, this.message});

  bool get isSuccess => status == 'SUCCESS';
  bool get needsBackgroundPermission => status == 'MISSING_BACKGROUND_LOCATION';
  bool get needsFinePermission => status == 'MISSING_FINE_LOCATION';
  bool get isLocationDisabled => status == 'LOCATION_DISABLED';
}

class NativeGeofenceStatus {
  final bool hasFineLocation;
  final bool hasCoarseLocation;
  final bool hasBackgroundLocation;
  final bool locationServicesEnabled;
  final bool hasActiveGeofence;
  final String? geofenceId;
  final String? receiverId;
  final double? latitude;
  final double? longitude;
  final int? radius;
  final String? lastTransition;
  final int lastTransitionAt;
  final bool isOutside;
  final int pendingEventCount;

  const NativeGeofenceStatus({
    required this.hasFineLocation,
    required this.hasCoarseLocation,
    required this.hasBackgroundLocation,
    required this.locationServicesEnabled,
    required this.hasActiveGeofence,
    this.geofenceId,
    this.receiverId,
    this.latitude,
    this.longitude,
    this.radius,
    this.lastTransition,
    this.lastTransitionAt = 0,
    this.isOutside = false,
    this.pendingEventCount = 0,
  });

  factory NativeGeofenceStatus.fromMap(Map<dynamic, dynamic> map) {
    return NativeGeofenceStatus(
      hasFineLocation: map['hasFineLocation'] == true,
      hasCoarseLocation: map['hasCoarseLocation'] == true,
      hasBackgroundLocation: map['hasBackgroundLocation'] == true,
      locationServicesEnabled: map['locationServicesEnabled'] == true,
      hasActiveGeofence: map['hasActiveGeofence'] == true,
      geofenceId: map['geofenceId']?.toString(),
      receiverId: map['receiverId']?.toString(),
      latitude: (map['latitude'] as num?)?.toDouble(),
      longitude: (map['longitude'] as num?)?.toDouble(),
      radius: (map['radius'] as num?)?.toInt(),
      lastTransition: map['lastTransition']?.toString(),
      lastTransitionAt: (map['lastTransitionAt'] as num?)?.toInt() ?? 0,
      isOutside: map['isOutside'] == true,
      pendingEventCount: (map['pendingEventCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Bridge to native Android Google Play Services GeofencingClient.
/// Safely no-ops on non-Android platforms.
class NativeGeofenceService {
  static const MethodChannel _channel = MethodChannel('eldercare/geofence');
  static bool _handlerRegistered = false;
  static void Function(Map<String, dynamic> event)? _transitionListener;

  static bool get isSupported => !kIsWeb && Platform.isAndroid;

  static void setTransitionListener(
    void Function(Map<String, dynamic> event)? listener,
  ) {
    _transitionListener = listener;
    if (!isSupported || _handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onGeofenceTransition' && call.arguments is Map) {
        final raw = Map<dynamic, dynamic>.from(call.arguments as Map);
        final mapped = raw.map((k, v) => MapEntry(k.toString(), v));
        _transitionListener?.call(mapped);
      }
    });
  }

  static Future<void> setDeviceId(String deviceId) async {
    if (!isSupported || deviceId.trim().isEmpty) return;
    try {
      await _channel.invokeMethod('setDeviceId', {'deviceId': deviceId.trim()});
    } catch (e) {
      debugPrint('[NativeGeofenceService] setDeviceId error: $e');
    }
  }

  static Future<void> configureAuthContext({
    required String supabaseUrl,
    required String supabaseAnonKey,
    required String userId,
    required String accessToken,
    String? refreshToken,
    int? tokenExpiresAtMs,
    String? caregiverId,
    String? deviceId,
    String? role,
  }) async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod('configureAuthContext', {
        'supabaseUrl': supabaseUrl,
        'supabaseAnonKey': supabaseAnonKey,
        'userId': userId,
        'accessToken': accessToken,
        'refreshToken': refreshToken,
        'tokenExpiresAtMs': tokenExpiresAtMs ?? 0,
        'caregiverId': caregiverId,
        if (deviceId != null && deviceId.trim().isNotEmpty)
          'deviceId': deviceId.trim(),
        if (role != null && role.isNotEmpty) 'role': role,
      });
    } catch (e) {
      debugPrint('[NativeGeofenceService] configureAuthContext error: $e');
    }
  }

  static Future<NativeGeofenceResult> registerGeofence({
    required String geofenceId,
    required String receiverId,
    required double latitude,
    required double longitude,
    required int radius,
    int? updatedAtMs,
    String? caregiverId,
  }) async {
    if (!isSupported) {
      return const NativeGeofenceResult(status: 'UNSUPPORTED');
    }
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'registerGeofence',
        {
          'geofenceId': geofenceId,
          'receiverId': receiverId,
          'latitude': latitude,
          'longitude': longitude,
          'radius': radius.toDouble(),
          'updatedAtMs': updatedAtMs ?? DateTime.now().millisecondsSinceEpoch,
          'caregiverId': caregiverId,
        },
      );
      return NativeGeofenceResult(
        status: res?['status']?.toString() ?? 'PLAY_SERVICES_ERROR',
        message: res?['message']?.toString(),
      );
    } catch (e) {
      debugPrint('[NativeGeofenceService] registerGeofence error: $e');
      return NativeGeofenceResult(
        status: 'PLAY_SERVICES_ERROR',
        message: e.toString(),
      );
    }
  }

  static Future<bool> removeGeofence() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('removeGeofence') ?? false;
    } catch (e) {
      debugPrint('[NativeGeofenceService] removeGeofence error: $e');
      return false;
    }
  }

  static Future<NativeGeofenceResult> restoreGeofence() async {
    if (!isSupported) {
      return const NativeGeofenceResult(status: 'UNSUPPORTED');
    }
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'restoreGeofence',
      );
      return NativeGeofenceResult(
        status: res?['status']?.toString() ?? 'PLAY_SERVICES_ERROR',
        message: res?['message']?.toString(),
      );
    } catch (e) {
      debugPrint('[NativeGeofenceService] restoreGeofence error: $e');
      return NativeGeofenceResult(
        status: 'PLAY_SERVICES_ERROR',
        message: e.toString(),
      );
    }
  }

  static Future<void> clearOnLogout() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod('clearOnLogout');
    } catch (e) {
      debugPrint('[NativeGeofenceService] clearOnLogout error: $e');
    }
  }

  static Future<NativeGeofenceStatus?> getStatus() async {
    if (!isSupported) return null;
    try {
      final map = await _channel.invokeMethod<Map<dynamic, dynamic>>('getStatus');
      if (map == null) return null;
      return NativeGeofenceStatus.fromMap(map);
    } catch (e) {
      debugPrint('[NativeGeofenceService] getStatus error: $e');
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>> consumePendingEvents() async {
    if (!isSupported) return const [];
    try {
      final raw = await _channel.invokeMethod<String>('consumePendingEvents');
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      debugPrint('[NativeGeofenceService] consumePendingEvents error: $e');
      return const [];
    }
  }

  /// Non-destructively reads queued native geofence events so callers only
  /// delete events via [ackPendingEvents] AFTER Supabase/FCM upload succeeds.
  static Future<List<Map<String, dynamic>>> peekPendingEvents() async {
    if (!isSupported) return const [];
    try {
      final raw = await _channel.invokeMethod<String>('peekPendingEvents');
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      debugPrint('[NativeGeofenceService] peekPendingEvents error: $e');
      return const [];
    }
  }

  /// Deletes only the successfully synced native geofence event IDs.
  static Future<void> ackPendingEvents(List<String> eventIds) async {
    if (!isSupported || eventIds.isEmpty) return;
    try {
      await _channel.invokeMethod('ackPendingEvents', {'ids': eventIds});
    } catch (e) {
      debugPrint('[NativeGeofenceService] ackPendingEvents error: $e');
    }
  }

  /// Triggers the periodic WorkManager heartbeat immediately (e.g., on reconnect).
  static Future<void> scheduleHeartbeatNow() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod('scheduleHeartbeatNow');
    } catch (e) {
      debugPrint('[NativeGeofenceService] scheduleHeartbeatNow error: $e');
    }
  }
}
