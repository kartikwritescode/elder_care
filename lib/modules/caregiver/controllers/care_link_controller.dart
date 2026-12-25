import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../app/utils/user_error_messages.dart';
import '../../../core/services/app_logger.dart';

class CareLinkInvite {
  final String inviteId;
  final String code;
  final DateTime expiresAt;

  const CareLinkInvite({
    required this.inviteId,
    required this.code,
    required this.expiresAt,
  });

  String get formattedCode {
    if (code.length != 12) return code;
    return '${code.substring(0, 4)}-${code.substring(4, 8)}-${code.substring(8, 12)}';
  }
}

class PendingCareLinkConsent {
  final String consentId;
  final String caregiverId;
  final String caregiverName;
  final DateTime expiresAt;

  const PendingCareLinkConsent({
    required this.consentId,
    required this.caregiverId,
    required this.caregiverName,
    required this.expiresAt,
  });
}

class CareLinkController extends GetxController {
  final SupabaseClient supabase = Supabase.instance.client;
  final careIdController = TextEditingController();
  final isLoading = false.obs;
  final activeInvite = Rxn<CareLinkInvite>();
  final pendingConsents = <PendingCareLinkConsent>[].obs;

  static final Random _secureRandom = Random.secure();
  static const int _maxCareIdAttempts = 10;

  @override
  void onClose() {
    careIdController.dispose();
    super.onClose();
  }

  /// Clears user-scoped invite/consent state on logout (permanent controller).
  void resetState() {
    careIdController.clear();
    activeInvite.value = null;
    pendingConsents.clear();
    isLoading.value = false;
  }

  /// Generates and assigns a CSPRNG 6-digit Care ID with bounded retry on
  /// database UNIQUE constraint conflict (23505) for legacy display compatibility.
  Future<String> generateAndAssignCareId(String userId) async {
    for (int attempt = 0; attempt < _maxCareIdAttempts; attempt++) {
      final candidate = (100000 + _secureRandom.nextInt(900000)).toString();
      try {
        final updated = await supabase
            .from('users')
            .update({'care_id': candidate})
            .eq('id', userId)
            .select('id')
            .timeout(const Duration(seconds: 15));
        if ((updated as List).isEmpty) {
          AppLogger.warn(
            'CareLinkController',
            'generateAndAssignCareId updated 0 rows for uid=$userId (check RLS policy)',
          );
          throw Exception('Could not update Care ID (permission or missing user row).');
        }
        return candidate;
      } on PostgrestException catch (e) {
        if (e.code == '23505') {
          continue;
        }
        rethrow;
      }
    }
    throw Exception('Could not generate a unique Care ID. Please try again.');
  }

  /// Receiver creates a single-use expiring 12-character CSPRNG invite code.
  Future<CareLinkInvite?> createInvite({
    int ttlMinutes = 30,
    int maxUses = 1,
  }) async {
    if (isLoading.value) return null;
    isLoading.value = true;
    try {
      final res = await supabase.rpc(
        'create_care_link_invite',
        params: {
          'p_ttl_minutes': ttlMinutes,
          'p_max_uses': maxUses,
        },
      ).timeout(const Duration(seconds: 15));
      final rows = res is List ? res : (res != null ? [res] : const []);
      if (rows.isEmpty) {
        throw 'Could not generate invite code.';
      }
      final row = Map<String, dynamic>.from(rows.first as Map);
      final parsedExpiry =
          DateTime.tryParse(row['expires_at']?.toString() ?? '')?.toLocal() ??
              DateTime.now().add(Duration(minutes: ttlMinutes));
      final code = (row['code'] ?? '').toString().trim();
      if (code.isEmpty) {
        throw 'Server returned an empty invite code.';
      }
      final invite = CareLinkInvite(
        inviteId: (row['invite_id'] ?? '').toString(),
        code: code,
        expiresAt: parsedExpiry,
      );
      activeInvite.value = invite;
      return invite;
    } on PostgrestException catch (e) {
      if (kDebugMode) {
        debugPrint('[CareLinkController] createInvite error: $e');
      }
      AppSnackbar.show(
        'Error',
        UserErrorMessages.friendlyError(
          e,
          fallback: 'Unable to generate an invite code right now. Please try again in a moment.',
        ),
        backgroundColor: Colors.red,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
      return null;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[CareLinkController] createInvite error: $e');
      }
      AppSnackbar.show(
        'Error',
        UserErrorMessages.friendlyError(
          e,
          fallback: 'Could not generate invite code. Please check your internet and try again.',
        ),
        backgroundColor: Colors.red,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
      return null;
    } finally {
      isLoading.value = false;
    }
  }

  /// Receiver loads pending caregiver link approval requests.
  Future<void> fetchPendingConsents() async {
    try {
      final res = await supabase
          .rpc('get_pending_care_link_consents')
          .timeout(const Duration(seconds: 15));
      if (res is! List) {
        pendingConsents.clear();
        return;
      }
      pendingConsents.assignAll(
        res.map((raw) {
          final row = Map<String, dynamic>.from(raw as Map);
          return PendingCareLinkConsent(
            consentId: (row['consent_id'] ?? '').toString(),
            caregiverId: (row['caregiver_id'] ?? '').toString(),
            caregiverName: row['caregiver_name']?.toString() ?? 'Caregiver',
            expiresAt:
                DateTime.tryParse(row['expires_at']?.toString() ?? '')?.toLocal() ??
                    DateTime.now().add(const Duration(hours: 24)),
          );
        }),
      );
    } catch (_) {
      pendingConsents.clear();
    }
  }

  /// Receiver approves or rejects a pending caregiver link request.
  Future<bool> respondToConsent(String consentId, {required bool approve}) async {
    isLoading.value = true;
    try {
      await supabase.rpc(
        'respond_care_link_consent',
        params: {
          'p_consent_id': consentId,
          'p_approve': approve,
        },
      ).timeout(const Duration(seconds: 15));
      pendingConsents.removeWhere((c) => c.consentId == consentId);
      AppSnackbar.show(
        approve ? 'Approved' : 'Rejected',
        approve
            ? 'Caregiver is now linked to your account.'
            : 'Link request rejected.',
        backgroundColor: approve ? Colors.green : Colors.orange,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
      return true;
    } catch (e) {
      AppSnackbar.show(
        'Error',
        UserErrorMessages.friendlyError(
          e,
          fallback: 'Could not update this request. Please check your internet and try again.',
        ),
        backgroundColor: Colors.red,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /// Caregiver submits a 12-character invite code via server-enforced RPC.
  /// Linking completes ONLY after the care receiver explicitly approves it.
  Future<bool> linkToReceiver() async {
    if (isLoading.value) return false;
    final normalized = careIdController.text
        .trim()
        .toUpperCase()
        .replaceAll(RegExp(r'[^A-Z0-9]'), '');

    if (normalized.length != 12) {
      AppSnackbar.show(
        'Invalid Code',
        'Please enter the 12-character invite code from your care receiver.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return false;
    }

    isLoading.value = true;
    try {
      final caregiverId = supabase.auth.currentUser?.id;
      if (caregiverId == null) {
        throw 'Authentication error. Please log in again.';
      }

      final res = await supabase.rpc(
        'request_care_link_with_invite',
        params: {'p_code': normalized},
      ).timeout(const Duration(seconds: 15));
      final rows = res is List ? res : (res != null ? [res] : const []);
      if (rows.isEmpty) {
        throw 'Could not submit invite request.';
      }
      final row = Map<String, dynamic>.from(rows.first as Map);
      final ok = row['ok'] == true;
      if (!ok) {
        throw row['error_message']?.toString() ?? 'Invalid or expired invite code.';
      }

      careIdController.clear();
      AppSnackbar.show(
        'Request Sent',
        'Ask your care receiver to approve your link request on their phone.',
        backgroundColor: Colors.green,
        colorText: Colors.white,
        duration: const Duration(seconds: 5),
      );
      return true;
    } catch (e) {
      AppSnackbar.show(
        'Error',
        UserErrorMessages.friendlyError(
          e,
          fallback: 'Could not send link request. Check the 12-character code and try again.',
        ),
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return false;
    } finally {
      isLoading.value = false;
    }
  }
}
