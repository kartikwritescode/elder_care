import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// Centralized CacheManager for ElderCare remote images.
/// Configures bounded storage (max 150 objects, 14 days retention) to prevent
/// unbounded disk consumption on elderly devices.
class AppImageCacheManager {
  static const String key = 'eldercare_image_cache';

  /// Query parameters known to be volatile auth/signing tokens that should be
  /// stripped so signed URLs reuse cached entries while distinct non-auth query
  /// parameters (e.g. DiceBear `seed=...`, resize transforms) remain preserved.
  static const Set<String> _volatileQueryParams = {
    'token',
    'expires',
    'expiry',
    'exp',
    'sig',
    'signature',
    'x-amz-algorithm',
    'x-amz-credential',
    'x-amz-date',
    'x-amz-expires',
    'x-amz-security-token',
    'x-amz-signature',
    'x-amz-signedheaders',
    'googleaccessid',
    'policy',
    'key-pair-id',
  };

  static final CacheManager instance = CacheManager(
    Config(
      key,
      stalePeriod: const Duration(days: 14),
      maxNrOfCacheObjects: 150,
      repo: JsonCacheInfoRepository(databaseName: key),
      fileService: HttpFileService(),
    ),
  );

  /// Clears the entire disk cache for remote images (e.g., during full reset).
  static Future<void> emptyCache() async {
    try {
      await instance.emptyCache();
    } catch (_) {}
  }

  /// Removes a specific URL from cache if updated.
  static Future<void> evictUrl(String url) async {
    try {
      final cacheKey = getStableCacheKey(url);
      await instance.removeFile(cacheKey);
    } catch (_) {}
  }

  /// Generates a stable cache key by stripping only known volatile auth/signature
  /// query parameters while keeping meaningful asset query params (e.g. `seed`).
  static String getStableCacheKey(String url) {
    if (url.isEmpty) return '';
    try {
      final uri = Uri.parse(url);
      if (!uri.hasQuery) return url;

      final kept = <String, List<String>>{};
      uri.queryParametersAll.forEach((k, values) {
        if (!_volatileQueryParams.contains(k.toLowerCase())) {
          kept[k] = values;
        }
      });

      final base = '${uri.origin}${uri.path}';
      if (kept.isEmpty) return base;

      final sortedKeys = kept.keys.toList()..sort();
      final queryParts = <String>[];
      for (final k in sortedKeys) {
        for (final v in kept[k]!) {
          queryParts.add(
            '${Uri.encodeQueryComponent(k)}=${Uri.encodeQueryComponent(v)}',
          );
        }
      }
      return '$base?${queryParts.join('&')}';
    } catch (_) {
      return url;
    }
  }
}
