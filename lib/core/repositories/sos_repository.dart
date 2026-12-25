import 'package:supabase_flutter/supabase_flutter.dart';

/// Thin repository encapsulating `sos_alerts` insert/query/ack operations.
class SosRepository {
  final SupabaseClient? _supabase;

  SosRepository({SupabaseClient? supabase})
      : _supabase = supabase ?? _safeClient();

  static SupabaseClient? _safeClient() {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Inserts an SOS row using `null` when GPS is unavailable, falling back to
  /// `0.0` ONLY if the live DB rejects NULL with PostgreSQL `23502`.
  Future<String> insertAlert({
    required String userId,
    required double? lat,
    required double? lng,
    required String message,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final client = _supabase;
    if (client == null) {
      throw StateError('Supabase client unavailable');
    }

    Future<String> exec(double? la, double? ln) async {
      final insertedRow = await client
          .from('sos_alerts')
          .insert({
            'user_id': userId,
            'lat': la,
            'lng': ln,
            'message': message,
            'handled': false,
          })
          .select('id')
          .single()
          .timeout(timeout);
      return insertedRow['id']?.toString() ?? '';
    }

    try {
      return await exec(lat, lng);
    } on PostgrestException catch (e) {
      if (lat == null && lng == null && e.code == '23502') {
        return await exec(0.0, 0.0);
      }
      rethrow;
    }
  }

  /// Fetches recent unhandled SOS alerts across [targetUserIds].
  Future<List<Map<String, dynamic>>> fetchUnhandled(
    List<String> targetUserIds, {
    int limit = 20,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final client = _supabase;
    if (client == null || targetUserIds.isEmpty) return const [];
    final rows = await (targetUserIds.length == 1
        ? client
            .from('sos_alerts')
            .select()
            .eq('user_id', targetUserIds.first)
            .eq('handled', false)
            .order('created_at', ascending: false)
            .limit(limit)
        : client
            .from('sos_alerts')
            .select()
            .inFilter('user_id', targetUserIds)
            .eq('handled', false)
            .order('created_at', ascending: false)
            .limit(limit))
        .timeout(timeout);
    return (rows as List)
        .whereType<Map>()
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
  }

  /// Marks [alertIds] as `handled = true` in a single batched UPDATE and
  /// returns the IDs confirmed updated by Postgres.
  Future<Set<String>> markHandledBatch(
    List<String> alertIds, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final client = _supabase;
    final cleanIds = alertIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (client == null || cleanIds.isEmpty) return const {};

    final updated = await client
        .from('sos_alerts')
        .update({'handled': true})
        .inFilter('id', cleanIds)
        .select('id')
        .timeout(timeout);

    final updatedIds = <String>{};
    for (final row in (updated as List)) {
      final id = (row as Map)['id']?.toString();
      if (id != null && id.isNotEmpty) updatedIds.add(id);
    }
    return updatedIds;
  }
}
