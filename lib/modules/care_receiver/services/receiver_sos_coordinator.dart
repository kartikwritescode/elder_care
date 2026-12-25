import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/repositories/sos_repository.dart';
import '../../../core/services/cache_service.dart';

/// Cohesive coordinator extracted from `ReceiverDashboardController` owning
/// SOS persistence (via [SosRepository]), offline queue management, and alert copy.
class ReceiverSosCoordinator {
  static const Duration offlineSosTtl = Duration(hours: 24);
  static const int maxOfflineSosQueue = 10;

  final SosRepository _sosRepo;
  final CacheService _cache;

  ReceiverSosCoordinator({
    SupabaseClient? supabase,
    SosRepository? sosRepo,
    CacheService? cache,
  })  : _sosRepo = sosRepo ?? SosRepository(supabase: supabase),
        _cache = cache ?? CacheService.instance;

  static String queueKey(String uid) =>
      CacheService.userKey(uid, 'pending_sos_queue');

  /// Pure helper filtering expired offline SOS items (> [ttl]).
  static List<Map<String, dynamic>> pruneExpiredItems(
    List<Map<String, dynamic>> items, {
    required DateTime nowUtc,
    Duration ttl = offlineSosTtl,
  }) {
    return items.where((item) {
      final queuedAt = DateTime.tryParse(item['queued_at']?.toString() ?? '');
      if (queuedAt == null) return true;
      return nowUtc.difference(queuedAt) <= ttl;
    }).toList();
  }

  /// Pure helper building SOS title/body strings based on sender name & GPS state.
  static ({String title, String body}) buildAlertCopy({
    required String senderName,
    required bool hasLocation,
    required bool usedLastKnown,
  }) {
    final cleanName = senderName.trim();
    final title = cleanName.isNotEmpty ? 'SOS from $cleanName' : 'EMERGENCY SOS';
    final subject = cleanName.isNotEmpty ? cleanName : 'Receiver';
    final body = hasLocation
        ? (usedLastKnown
            ? '$subject triggered an SOS alert (using cached location).'
            : '$subject has triggered an SOS alert!')
        : '$subject triggered an SOS alert (location unavailable).';
    return (title: title, body: body);
  }

  Future<String> insertSosRow({
    required String userId,
    required double? lat,
    required double? lng,
    required String message,
  }) {
    return _sosRepo.insertAlert(
      userId: userId,
      lat: lat,
      lng: lng,
      message: message,
    );
  }

  Future<void> enqueueOfflineSos(String uid, Map<String, dynamic> entry) async {
    try {
      final key = queueKey(uid);
      final cached = _cache.get<List<Map<String, dynamic>>>(
        key,
        fromJson: (raw) => raw is List
            ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : <Map<String, dynamic>>[],
      );
      final list = List<Map<String, dynamic>>.from(cached?.data ?? const []);
      list.add(entry);
      final trimmed = list.length > maxOfflineSosQueue
          ? list.sublist(list.length - maxOfflineSosQueue)
          : list;
      await _cache.set(key, trimmed);
    } catch (_) {}
  }

  List<Map<String, dynamic>> loadPendingOfflineSos(String uid) {
    try {
      final cached = _cache.get<List<Map<String, dynamic>>>(
        queueKey(uid),
        fromJson: (raw) => raw is List
            ? raw.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
            : <Map<String, dynamic>>[],
      );
      return List<Map<String, dynamic>>.from(cached?.data ?? const []);
    } catch (_) {
      return const [];
    }
  }

  Future<void> savePendingOfflineSos(
    String uid,
    List<Map<String, dynamic>> remaining,
  ) async {
    final key = queueKey(uid);
    if (remaining.isEmpty) {
      await _cache.remove(key);
    } else {
      await _cache.set(key, remaining);
    }
  }
}
