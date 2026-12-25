import '../../../core/services/cache_service.dart';

/// Cohesive vitals parsing, freshness evaluation, and caching helper extracted
/// from `CaregiverDashboardController`.
class CaregiverVitalsController {
  CaregiverVitalsController._();

  static const Duration staleThreshold = Duration(minutes: 15);

  /// Pure helper selecting the newest reading per vital type from a single
  /// descending query result.
  static Map<String, Map<String, dynamic>> pickLatestVitalPerType(
    List<Map<String, dynamic>> rows,
  ) {
    final picked = <String, Map<String, dynamic>>{};
    for (final row in rows) {
      final type = row['type']?.toString();
      if (type == null || type.isEmpty || picked.containsKey(type)) continue;
      picked[type] = row;
      if (picked.length >= 3) break;
    }
    return picked;
  }

  /// Evaluates whether vitals are fresh or stale and formats the UI status message.
  static ({bool isStale, String message}) evaluateFreshness(
    DateTime? lastUpdate,
    DateTime now,
  ) {
    if (lastUpdate == null) {
      return (isStale: true, message: '');
    }
    final diff = now.difference(lastUpdate);
    if (diff > staleThreshold) {
      final msg = diff.inHours >= 1
          ? 'Stale • ${diff.inHours}h ago'
          : 'Stale • ${diff.inMinutes}m ago';
      return (isStale: true, message: msg);
    }
    return (isStale: false, message: 'Live');
  }

  /// Parses a numeric vital reading from `num` or numeric `String`.
  static double? parseNumericVital(dynamic rawVal) {
    if (rawVal is num) return rawVal.toDouble();
    return double.tryParse(rawVal?.toString() ?? '');
  }

  /// Loads cached vitals snapshot for [receiverId].
  static Map<String, dynamic>? loadCached(String receiverId) {
    final cacheKey = CacheService.userKey(receiverId, 'vitals');
    return CacheService.instance
        .get<Map<String, dynamic>>(
          cacheKey,
          fromJson: (json) => Map<String, dynamic>.from(json as Map),
        )
        ?.data;
  }

  /// Persists the latest vitals snapshot for [receiverId].
  static Future<void> saveCached({
    required String receiverId,
    required String heartRate,
    required String oxygen,
    required bool fallDetected,
    required DateTime? timestamp,
  }) async {
    final cacheKey = CacheService.userKey(receiverId, 'vitals');
    await CacheService.instance.set(cacheKey, {
      'heart_rate': heartRate,
      'oxygen': oxygen,
      'fall_detected': fallDetected,
      'timestamp': timestamp?.toUtc().toIso8601String(),
    });
  }
}
