import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/app_logger.dart';

/// Thin repository encapsulating `care_links` read queries.
class CareLinkRepository {
  static const Duration _defaultTimeout = Duration(seconds: 15);
  final SupabaseClient? _supabase;

  CareLinkRepository({SupabaseClient? supabase})
      : _supabase = supabase ?? _safeClient();

  static SupabaseClient? _safeClient() {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Returns all unique receiver IDs linked to [caregiverId].
  Future<List<String>> getLinkedReceiverIds(
    String caregiverId, {
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || caregiverId.isEmpty) return const [];
    final rows = await _supabase
        .from('care_links')
        .select('receiver_id')
        .eq('caregiver_id', caregiverId)
        .timeout(timeout);
    return (rows as List)
        .map((row) => (row as Map)['receiver_id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
  }

  /// Returns all unique caregiver IDs linked to [receiverId].
  Future<List<String>> getLinkedCaregiverIds(
    String receiverId, {
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || receiverId.isEmpty) return const [];
    final rows = await _supabase
        .from('care_links')
        .select('caregiver_id')
        .eq('receiver_id', receiverId)
        .timeout(timeout);
    return (rows as List)
        .map((row) => (row as Map)['caregiver_id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
  }

  /// Returns the first linked partner ID (uses `limit(1)` to avoid PGRST116).
  Future<String?> getFirstPartnerId({
    required String userId,
    required String role,
    String? preferredReceiverId,
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || userId.isEmpty) return null;
    final rows = role == 'receiver'
        ? await _supabase
            .from('care_links')
            .select('caregiver_id')
            .eq('receiver_id', userId)
            .limit(1)
            .timeout(timeout)
        : (preferredReceiverId != null && preferredReceiverId.isNotEmpty
            ? await _supabase
                .from('care_links')
                .select('receiver_id')
                .eq('caregiver_id', userId)
                .eq('receiver_id', preferredReceiverId)
                .limit(1)
                .timeout(timeout)
            : await _supabase
                .from('care_links')
                .select('receiver_id')
                .eq('caregiver_id', userId)
                .limit(1)
                .timeout(timeout));
    if ((rows as List).isEmpty) return null;
    final row = rows.first as Map;
    final col = role == 'receiver' ? 'caregiver_id' : 'receiver_id';
    final value = row[col]?.toString();
    return (value != null && value.isNotEmpty) ? value : null;
  }

  /// Checks whether [userId] has at least one care link for [role].
  Future<bool> hasAnyLink({
    required String userId,
    required String role,
    Duration timeout = _defaultTimeout,
  }) async {
    try {
      final partner = await getFirstPartnerId(
        userId: userId,
        role: role,
        timeout: timeout,
      );
      return partner != null;
    } catch (e) {
      AppLogger.warn('CareLinkRepository', 'hasAnyLink failed: ${e.runtimeType}');
      rethrow;
    }
  }
}
