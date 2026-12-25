// core/services/location_service.dart

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'adaptive_location_policy.dart';

class LocationService {
  static const Duration _dbTimeout = Duration(seconds: 15);
  final SupabaseClient _supabase = Supabase.instance.client;
  bool _isUpdatingLocation = false;

  void _log(String message) {
    if (kDebugMode) {
      debugPrint(message);
    }
  }

  /* -------------------------------------------------------------------------- */
  /*                          1) Permission + Service                           */
  /* -------------------------------------------------------------------------- */

  /// Requests location service + permission on DEVICE (receiver phone).
  Future<bool> requestPermissions() async {
    _log('[LocationService] Requesting permissions...');

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      _log('[LocationService] Location services are disabled.');
      return false;
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      _log('[LocationService] Location permission not granted.');
      return false;
    }

    _log('[LocationService] Permissions granted.');
    return true;
  }

  /* -------------------------------------------------------------------------- */
  /*                     2) Update Receiver Location to Supabase                */
  /* -------------------------------------------------------------------------- */

  /// Called on RECEIVER SIDE when fallback tracking runs.
  /// Guarded against overlapping calls, hung GPS fixes, and stale/invalid coords.
  Future<void> updateLocationInSupabase() async {
    if (_isUpdatingLocation) return;
    final user = _supabase.auth.currentUser;
    if (user == null) return;

    _isUpdatingLocation = true;
    try {
      final loc = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      ).timeout(const Duration(seconds: 12));

      if (!AdaptiveLocationPolicy.isValidLatLng(loc.latitude, loc.longitude)) {
        _log('[LocationService] Skipping invalid coordinates');
        return;
      }

      if (_supabase.auth.currentUser?.id != user.id) return;

      final fixUtc = loc.timestamp.toUtc();
      final fixIso = fixUtc.toIso8601String();
      final nowIso = DateTime.now().toUtc().toIso8601String();

      await _supabase.from('user_locations').upsert({
        'user_id': user.id,
        'latitude': loc.latitude,
        'longitude': loc.longitude,
        'last_activity_at': nowIso,
        'updated_at': fixIso,
      }, onConflict: 'user_id').timeout(_dbTimeout);

      _log('[LocationService] Location updated (fix=$fixIso)');
    } catch (e) {
      _log('[LocationService] updateLocationInSupabase error: ${e.runtimeType}');
    } finally {
      _isUpdatingLocation = false;
    }
  }

  /* -------------------------------------------------------------------------- */
  /*                       3) Fetch Receiver Location (Caregiver Side)          */
  /* -------------------------------------------------------------------------- */

  /// Fetches the MOST RECENT location of the linked user.
  Future<Map<String, dynamic>?> getLocationOfLinkedUser(String linkedUserId) async {
    _log('[LocationService] Fetching latest location...');

    final res = await _supabase
        .from('user_locations')
        .select()
        .eq('user_id', linkedUserId)
        .maybeSingle()
        .timeout(_dbTimeout);

    return res;
  }

  /* -------------------------------------------------------------------------- */
  /*                      4) Fetch Saved Geofence from Supabase                 */
  /* -------------------------------------------------------------------------- */

  Future<Map<String, dynamic>?> fetchGeofence(String receiverId) async {
    try {
      _log('[LocationService] Fetching geofence...');

      final res = await _supabase
          .from('geofences')
          .select()
          .eq('receiver_id', receiverId)
          .order('updated_at', ascending: false)
          .limit(1)
          .maybeSingle()
          .timeout(_dbTimeout);

      return res;
    } catch (e) {
      _log('[LocationService] Error fetching geofence: ${e.runtimeType}');
      return null;
    }
  }

  /* -------------------------------------------------------------------------- */
  /*                        5) Save / Update Geofence                           */
  /* -------------------------------------------------------------------------- */

  Future<bool> saveGeofence(
      String receiverId, double lat, double lng, int radius) async {
    try {
      if (!AdaptiveLocationPolicy.isValidLatLng(lat, lng)) {
        _log('[LocationService] Rejected invalid geofence coords');
        return false;
      }
      final clampedRadius = radius.clamp(50, 10000);
      final nowUtcIso = DateTime.now().toUtc().toIso8601String();
      _log('[LocationService] Saving geofence (r=${clampedRadius}m)...');

      final existing = await fetchGeofence(receiverId);

      if (existing != null) {
        await _supabase
            .from('geofences')
            .update({
          'latitude': lat,
          'longitude': lng,
          'radius': clampedRadius,
          'updated_at': nowUtcIso,
        })
            .eq('id', existing['id'])
            .timeout(_dbTimeout);
      } else {
        await _supabase.from('geofences').insert({
          'receiver_id': receiverId,
          'latitude': lat,
          'longitude': lng,
          'radius': clampedRadius,
          'updated_at': nowUtcIso,
        }).timeout(_dbTimeout);
      }

      _log('[LocationService] Geofence saved.');
      return true;
    } catch (e) {
      _log('[LocationService] Error saving geofence: ${e.runtimeType}');
      return false;
    }
  }

  /* -------------------------------------------------------------------------- */
  /*                           6) Remove Geofence                               */
  /* -------------------------------------------------------------------------- */

  Future<bool> removeGeofence(String receiverId) async {
    try {
      _log('[LocationService] Removing geofence...');
      await _supabase
          .from('geofences')
          .delete()
          .eq('receiver_id', receiverId)
          .timeout(_dbTimeout);
      _log('[LocationService] Geofence removed.');
      return true;
    } catch (e) {
      _log('[LocationService] Error removing geofence: ${e.runtimeType}');
      return false;
    }
  }

  /* -------------------------------------------------------------------------- */
  /*                     Simple Helper: Get Current Location                    */
  /* -------------------------------------------------------------------------- */

  /// Returns the current device location WITHOUT updating Supabase.
  /// Used for SOS alert and other features that need raw coordinates.
  Future<Position?> getCurrentLocation() async {
    try {
      final permissionGranted = await requestPermissions();
      if (!permissionGranted) return null;

      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
    } catch (e) {
      _log('[LocationService] Error getting location: ${e.runtimeType}');
      return null;
    }
  }
}
