import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/app_logger.dart';

/// Thin repository encapsulating `dose_logs` and `device_alarm_health` reads.
class DoseLogRepository {
  static const Duration _defaultTimeout = Duration(seconds: 8);
  final SupabaseClient? _supabase;

  DoseLogRepository({SupabaseClient? supabase})
      : _supabase = supabase ?? _safeClient();

  static SupabaseClient? _safeClient() {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Fetches `(task_id, status)` dose log rows for [receiverId] on [localDate].
  /// Returns `null` when unavailable/errored so callers can distinguish fallback mode
  /// from a legitimate empty day.
  Future<List<Map<String, dynamic>>?> fetchForDay({
    required String receiverId,
    required String localDate,
    int limit = 200,
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || receiverId.isEmpty) return null;
    try {
      final rows = await _supabase
          .from('dose_logs')
          .select('task_id, status')
          .eq('receiver_id', receiverId)
          .eq('local_date', localDate)
          .limit(limit)
          .timeout(timeout);
      return (rows as List)
          .whereType<Map>()
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
    } catch (e) {
      AppLogger.warn('DoseLogRepository', 'fetchForDay failed: $e');
      return null;
    }
  }

  /// Fetches recent completed/snoozed/missed/dismissed updates for notifications view.
  Future<List<Map<String, dynamic>>> fetchRecentUpdates({
    required String receiverId,
    int limit = 10,
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || receiverId.isEmpty) return const [];
    try {
      final rows = await _supabase
          .from('dose_logs')
          .select(
            'id, title_snapshot, dosage_snapshot, status, scheduled_for, acted_at, last_event_at, snooze_count',
          )
          .eq('receiver_id', receiverId)
          .inFilter('status', const ['taken', 'snoozed', 'missed', 'dismissed'])
          .order('last_event_at', ascending: false)
          .limit(limit)
          .timeout(timeout);
      return (rows as List)
          .whereType<Map>()
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
    } catch (e) {
      AppLogger.warn('DoseLogRepository', 'fetchRecentUpdates failed: $e');
      return const [];
    }
  }

  /// Fetches device alarm readiness status for [receiverId].
  Future<Map<String, dynamic>?> fetchDeviceAlarmHealth(
    String receiverId, {
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || receiverId.isEmpty) return null;
    try {
      return await _supabase
          .from('device_alarm_health')
          .select()
          .eq('user_id', receiverId)
          .maybeSingle()
          .timeout(timeout);
    } catch (e) {
      AppLogger.warn('DoseLogRepository', 'fetchDeviceAlarmHealth failed: $e');
      return null;
    }
  }
}
