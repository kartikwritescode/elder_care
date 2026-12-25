import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'native_geofence_service.dart';

/// Generates and persists a stable per-installation UUID v4 so the 1-to-1
/// active-device lock can distinguish physical devices across logins, logouts,
/// and account switches.
///
/// Stored under a non-user-namespaced key (`app:installation_device_id`) so
/// `CacheService.clearUserCache()` and `CacheService.clearAll()` never wipe it.
class DeviceIdentityService {
  DeviceIdentityService._();

  static const String storageKey = 'app:installation_device_id';
  static final RegExp _uuidV4Regex = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    caseSensitive: false,
  );
  static final Random _secureRandom = Random.secure();

  static String? _cachedDeviceId;

  /// Generates a RFC-4122 UUID v4 using [random] (defaults to [Random.secure]).
  static String generateUuidV4({Random? random}) {
    final rng = random ?? _secureRandom;
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    // Set version 4 (0100xxxx) and RFC-4122 variant (10xxxxxx).
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;

    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-'
        '${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  /// Returns `true` if [value] is a well-formed UUID v4 string.
  static bool isValidUuidV4(String? value) {
    if (value == null) return false;
    return _uuidV4Regex.hasMatch(value.trim());
  }

  /// Returns the persistent installation device ID, creating and storing one
  /// on first call. On Android, optionally mirrors the ID into native
  /// `GeofencePrefs` so background `MyFirebaseMessagingService.onNewToken()`
  /// guards its PATCH request with `active_device_id`.
  static Future<String> getOrCreateDeviceId({
    SharedPreferences? prefs,
    bool mirrorToNative = true,
  }) async {
    if (prefs == null && isValidUuidV4(_cachedDeviceId)) {
      if (mirrorToNative) {
        await NativeGeofenceService.setDeviceId(_cachedDeviceId!);
      }
      return _cachedDeviceId!;
    }

    final store = prefs ?? await SharedPreferences.getInstance();
    final stored = store.getString(storageKey)?.trim();
    final String deviceId;
    if (stored != null && isValidUuidV4(stored)) {
      deviceId = stored;
    } else {
      deviceId = generateUuidV4();
      await store.setString(storageKey, deviceId);
    }

    if (prefs == null) {
      _cachedDeviceId = deviceId;
    }
    if (mirrorToNative) {
      await NativeGeofenceService.setDeviceId(deviceId);
    }
    return deviceId;
  }

  @visibleForTesting
  static void resetCacheForTest() {
    _cachedDeviceId = null;
  }
}
