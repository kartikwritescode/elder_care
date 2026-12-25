import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/adaptive_location_policy.dart';
import '../services/app_logger.dart';

/// Thin repository encapsulating `geofences` CRUD with `.select('id')` verification.
class GeofenceRepository {
  static const Duration _defaultTimeout = Duration(seconds: 10);
  final SupabaseClient? _supabase;

  GeofenceRepository({SupabaseClient? supabase})
      : _supabase = supabase ?? _safeClient();

  static SupabaseClient? _safeClient() {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Fetches the most recently updated geofence for [receiverId].
  Future<Map<String, dynamic>?> fetchLatest(
    String receiverId, {
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || receiverId.isEmpty) return null;
    try {
      return await _supabase
          .from('geofences')
          .select()
          .eq('receiver_id', receiverId)
          .order('updated_at', ascending: false)
          .limit(1)
          .maybeSingle()
          .timeout(timeout);
    } catch (e) {
      AppLogger.warn('GeofenceRepository', 'fetchLatest failed: ${e.runtimeType}');
      return null;
    }
  }

  /// Inserts or updates the receiver's geofence and returns the saved `id`,
  /// or `null` when validation fails, Supabase is unavailable, or RLS returns 0 rows.
  Future<String?> save({
    required String receiverId,
    required double lat,
    required double lng,
    required int radius,
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || receiverId.isEmpty) return null;
    if (!AdaptiveLocationPolicy.isValidLatLng(lat, lng)) return null;

    final clampedRadius = radius.clamp(50, 10000);
    final nowUtcIso = DateTime.now().toUtc().toIso8601String();
    try {
      final existing = await fetchLatest(receiverId, timeout: timeout);
      List<dynamic> res;
      if (existing != null) {
        res = await _supabase
            .from('geofences')
            .update({
              'latitude': lat,
              'longitude': lng,
              'radius': clampedRadius,
              'updated_at': nowUtcIso,
            })
            .eq('id', existing['id'])
            .select('id')
            .timeout(timeout);
      } else {
        res = await _supabase
            .from('geofences')
            .insert({
              'receiver_id': receiverId,
              'latitude': lat,
              'longitude': lng,
              'radius': clampedRadius,
              'updated_at': nowUtcIso,
            })
            .select('id')
            .timeout(timeout);
      }

      if (res.isEmpty) {
        AppLogger.warn(
          'GeofenceRepository',
          'save affected 0 rows for receiver=$receiverId (check RLS policy)',
        );
        return null;
      }
      final savedId = (res.first as Map)['id']?.toString();
      return (savedId != null && savedId.isNotEmpty) ? savedId : 'gf_$receiverId';
    } catch (e) {
      AppLogger.warn('GeofenceRepository', 'save failed: ${e.runtimeType}');
      return null;
    }
  }

  /// Removes all geofences for [receiverId] and verifies at least one row was deleted.
  Future<bool> remove(
    String receiverId, {
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || receiverId.isEmpty) return false;
    try {
      final res = await _supabase
          .from('geofences')
          .delete()
          .eq('receiver_id', receiverId)
          .select('id')
          .timeout(timeout);
      if ((res as List).isEmpty) {
        AppLogger.warn(
          'GeofenceRepository',
          'remove affected 0 rows for receiver=$receiverId (RLS or missing row)',
        );
        return false;
      }
      return true;
    } catch (e) {
      AppLogger.warn('GeofenceRepository', 'remove failed: ${e.runtimeType}');
      return false;
    }
  }
}
