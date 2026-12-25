import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/services/cache_service.dart';

/// Cohesive steps-sync helper extracted from `ReceiverDashboardController`.
class ReceiverStepsService {
  final SupabaseClient? _supabase;
  final CacheService _cache;

  ReceiverStepsService({
    SupabaseClient? supabase,
    CacheService? cache,
  })  : _supabase = supabase,
        _cache = cache ?? CacheService.instance;

  static String syncStateKey(String userId) =>
      CacheService.userKey(userId, 'steps_sync_state');

  /// Pure helper deciding whether a Health Connect step count requires a DB upsert.
  static bool shouldSyncSteps({
    required int steps,
    required String dateKey,
    required int? lastSyncedSteps,
    required String? lastSyncedDate,
  }) {
    if (steps < 0) return false;
    if (lastSyncedDate == dateKey && lastSyncedSteps == steps) return false;
    return true;
  }

  /// Pure helper computing the `[start, end]` local window for a prior `yyyy-MM-dd` date.
  static ({DateTime start, DateTime end})? buildPriorDayWindow(String? dateKey) {
    if (dateKey == null || dateKey.isEmpty) return null;
    final parsed = DateTime.tryParse(dateKey);
    if (parsed == null) return null;
    final start = DateTime(parsed.year, parsed.month, parsed.day);
    final end = start
        .add(const Duration(days: 1))
        .subtract(const Duration(milliseconds: 1));
    return (start: start, end: end);
  }

  ({String? date, int? steps}) loadSyncState(String userId) {
    try {
      final cached = _cache.get<Map<String, dynamic>>(
        syncStateKey(userId),
        fromJson: (j) => Map<String, dynamic>.from(j as Map),
      );
      if (cached == null) return (date: null, steps: null);
      return (
        date: cached.data['date']?.toString(),
        steps: (cached.data['steps'] as num?)?.toInt(),
      );
    } catch (_) {
      return (date: null, steps: null);
    }
  }

  Future<void> saveSyncState(String userId, String dateKey, int steps) async {
    try {
      await _cache.set(syncStateKey(userId), {
        'date': dateKey,
        'steps': steps,
      });
    } catch (_) {}
  }

  Future<void> upsertSteps({
    required String userId,
    required String dateKey,
    required int steps,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final client = _supabase;
    if (client == null) return;
    await client.from('steps_data').upsert(
      {
        'user_id': userId,
        'date': dateKey,
        'steps': steps,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      onConflict: 'user_id,date',
    ).timeout(timeout);
  }
}
