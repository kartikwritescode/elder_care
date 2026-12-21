import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ReceiverService {
  /// Returns the ID of the first receiver linked to the currently logged-in caregiver.
  /// Uses `limit(1)` instead of `maybeSingle()` so multi-link accounts never throw PGRST116.
  static Future<String?> getLinkedReceiverId() async {
    final supabase = Supabase.instance.client;
    final uid = supabase.auth.currentUser?.id;
    if (uid == null) return null;

    try {
      final rows = await supabase
          .from("care_links")
          .select("receiver_id")
          .eq("caregiver_id", uid)
          .limit(1);

      if (rows.isEmpty) return null;
      return rows.first["receiver_id"]?.toString();
    } catch (e) {
      debugPrint("getLinkedReceiverId ERROR: $e");
      return null;
    }
  }

  /// Returns the ID of the first caregiver linked to the currently logged-in receiver.
  /// Uses `limit(1)` instead of `maybeSingle()` so multi-link accounts never throw PGRST116.
  static Future<String?> getLinkedCaregiverId() async {
    final supabase = Supabase.instance.client;
    final uid = supabase.auth.currentUser?.id;
    if (uid == null) return null;

    try {
      final rows = await supabase
          .from("care_links")
          .select("caregiver_id")
          .eq("receiver_id", uid)
          .limit(1);

      if (rows.isEmpty) return null;
      return rows.first["caregiver_id"]?.toString();
    } catch (e) {
      debugPrint("getLinkedCaregiverId ERROR: $e");
      return null;
    }
  }
}
