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
  static String _pendingAuditKey(String userId) =>
      CacheService.userKey(userId, 'pending_consent_audits');
  static const int _maxPendingAudits = 20;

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
    final entry = {
      'user_id': userId,
      'purpose': purpose,
      'notice_version': currentNoticeVersion,
      'granted': granted,
      'recorded_at': recordedAt,
    };
    try {
      await flushPendingAudits(userId);
      await Supabase.instance.client.from('user_consents').insert(entry);
    } catch (e) {
      // Queue locally so offline consent/pause audit events sync later.
      await _enqueuePendingAudit(userId, entry);
      if (kDebugMode) {
        debugPrint('[ConsentService] remote audit queued (${e.runtimeType})');
      }
    }
  }

  static Future<void> _enqueuePendingAudit(
    String userId,
    Map<String, dynamic> entry,
  ) async {
    try {
      final cached = CacheService.instance.get<List<dynamic>>(
        _pendingAuditKey(userId),
      );
      final queue = <Map<String, dynamic>>[];
      if (cached != null) {
        for (final item in cached.data) {
          if (item is Map) queue.add(Map<String, dynamic>.from(item));
        }
      }
      queue.add(entry);
      if (queue.length > _maxPendingAudits) {
        queue.removeRange(0, queue.length - _maxPendingAudits);
      }
      await CacheService.instance.set(_pendingAuditKey(userId), queue);
    } catch (_) {}
  }

  /// Best-effort flush of queued offline consent/pause audit entries.
  static Future<void> flushPendingAudits(String userId) async {
    if (userId.isEmpty) return;
    try {
      final cached = CacheService.instance.get<List<dynamic>>(
        _pendingAuditKey(userId),
      );
      if (cached == null || cached.data.isEmpty) return;
      final remaining = <Map<String, dynamic>>[];
      for (final raw in cached.data) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        if (item['user_id'] != userId) continue;
        try {
          await Supabase.instance.client.from('user_consents').insert(item);
        } catch (_) {
          remaining.add(item);
        }
      }
      if (remaining.isEmpty) {
        await CacheService.instance.remove(_pendingAuditKey(userId));
      } else {
        await CacheService.instance.set(_pendingAuditKey(userId), remaining);
      }
    } catch (_) {}
  }
}
