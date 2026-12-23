import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'cache_service.dart';

/// Persists and audits the elder's informed consent for sharing & tracking
/// (REL-09, REL-10 DPDP Act Sec 6 / Rules Rule 3).
class ConsentService {
  ConsentService._();

  /// Increment whenever the privacy notice / shared data scope changes.
  static const String currentNoticeVersion = '2026-12-21-v1';

  static String _consentKey(String userId) =>
      CacheService.userKey(userId, 'tracking_consent');
  static String _pausedKey(String userId) =>
      CacheService.userKey(userId, 'sharing_paused');

  static bool hasActiveTrackingConsent(String userId) {
    final cached = CacheService.instance.get<Map<String, dynamic>>(
      _consentKey(userId),
      fromJson: (j) => Map<String, dynamic>.from(j as Map),
    );
    if (cached == null) return false;
    return cached.data['granted'] == true &&
        cached.data['notice_version'] == currentNoticeVersion;
  }

  static bool isSharingPaused(String userId) {
    final cached = CacheService.instance.get<Map<String, dynamic>>(
      _pausedKey(userId),
      fromJson: (j) => Map<String, dynamic>.from(j as Map),
    );
    return cached?.data['paused'] == true;
  }

  static Future<void> recordConsent({
    required String userId,
    required String purpose,
    required bool granted,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await CacheService.instance.set(_consentKey(userId), {
      'granted': granted,
      'purpose': purpose,
      'notice_version': currentNoticeVersion,
      'recorded_at': nowIso,
    });
    if (granted) {
      await setSharingPaused(userId: userId, paused: false, syncRemote: false);
    }
    await _syncRemoteAudit(
      userId: userId,
      purpose: purpose,
      granted: granted,
      recordedAt: nowIso,
    );
  }

  static Future<void> setSharingPaused({
    required String userId,
    required bool paused,
    bool syncRemote = true,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await CacheService.instance.set(_pausedKey(userId), {
      'paused': paused,
      'updated_at': nowIso,
    });
    if (syncRemote) {
      await _syncRemoteAudit(
        userId: userId,
        purpose: paused ? 'sharing_paused' : 'sharing_resumed',
        granted: !paused,
        recordedAt: nowIso,
      );
    }
  }

  static Future<void> _syncRemoteAudit({
    required String userId,
    required String purpose,
    required bool granted,
    required String recordedAt,
  }) async {
    try {
      await Supabase.instance.client.from('user_consents').insert({
        'user_id': userId,
        'purpose': purpose,
        'notice_version': currentNoticeVersion,
        'granted': granted,
        'recorded_at': recordedAt,
      });
    } catch (e) {
      // Non-fatal if migration 20261221030000 has not been applied yet.
      if (kDebugMode) {
        debugPrint('[ConsentService] remote audit skipped: ${e.runtimeType}');
      }
    }
  }
}
