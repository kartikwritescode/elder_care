import 'package:supabase_flutter/supabase_flutter.dart';

/// Thin repository encapsulating direct-chat RPC resolution.
class ChatRepository {
  static const Duration _defaultTimeout = Duration(seconds: 15);
  final SupabaseClient? _supabase;

  ChatRepository({SupabaseClient? supabase})
      : _supabase = supabase ?? _safeClient();

  static SupabaseClient? _safeClient() {
    try {
      return Supabase.instance.client;
    } catch (_) {
      return null;
    }
  }

  /// Resolves (or creates) the direct chat ID between [userA] and [userB]
  /// via the `get_direct_chat` RPC.
  Future<String?> resolveDirectChat({
    required String userA,
    required String userB,
    Duration timeout = _defaultTimeout,
  }) async {
    if (_supabase == null || userA.isEmpty || userB.isEmpty) return null;
    final rpcResult = await _supabase.rpc(
      'get_direct_chat',
      params: {
        'user_a': userA,
        'user_b': userB,
      },
    ).timeout(timeout);

    if (rpcResult is String && rpcResult.isNotEmpty) {
      return rpcResult;
    }
    if (rpcResult is Map && rpcResult['chat_id'] != null) {
      return rpcResult['chat_id'].toString();
    }
    if (rpcResult is List && rpcResult.isNotEmpty) {
      final first = rpcResult.first;
      if (first is Map && first['chat_id'] != null) {
        return first['chat_id'].toString();
      }
      if (first is String && first.isNotEmpty) {
        return first;
      }
    }
    return null;
  }
}
