import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../repositories/care_link_repository.dart';

class ReceiverService {
  /// Returns ALL caregiver IDs linked to the currently logged-in receiver.
  /// Never uses `maybeSingle()` so multi-link accounts never throw PGRST116.
  // TODO: add `.eq('status', 'active')` once confirmed by live schema SQL check.
  static Future<List<String>> getLinkedCaregiverIds() async {
    final supabase = Supabase.instance.client;
    final uid = supabase.auth.currentUser?.id;
    if (uid == null) return const [];

    try {
      return await CareLinkRepository(supabase: supabase)
          .getLinkedCaregiverIds(uid);
    } catch (e) {
      debugPrint("getLinkedCaregiverIds ERROR: $e");
      return const [];
    }
  }

  /// Returns the ID of the first receiver linked to the currently logged-in caregiver.
  /// Uses `limit(1)` instead of `maybeSingle()` so multi-link accounts never throw PGRST116.
  // TODO: add `.eq('status', 'active')` once confirmed by live schema SQL check.
  static Future<String?> getLinkedReceiverId() async {
    final supabase = Supabase.instance.client;
    final uid = supabase.auth.currentUser?.id;
    if (uid == null) return null;

    try {
      return await CareLinkRepository(supabase: supabase)
          .getFirstPartnerId(userId: uid, role: 'caregiver');
    } catch (e) {
      debugPrint("getLinkedReceiverId ERROR: $e");
      return null;
    }
  }

  /// Returns the ID of the first caregiver linked to the currently logged-in receiver.
  /// Uses [getLinkedCaregiverIds] so multi-link accounts never throw PGRST116.
  static Future<String?> getLinkedCaregiverId() async {
    final ids = await getLinkedCaregiverIds();
    return ids.isNotEmpty ? ids.first : null;
  }
}
