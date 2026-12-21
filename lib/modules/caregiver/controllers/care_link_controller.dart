import 'dart:math';
import 'package:elder_care/modules/dashboard/views/main_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class CareLinkController extends GetxController {
  final SupabaseClient supabase = Supabase.instance.client;
  final careIdController = TextEditingController();
  final isLoading = false.obs;

  static final Random _secureRandom = Random.secure();
  static const int _maxCareIdAttempts = 10;

  @override
  void onClose() {
    careIdController.dispose();
    super.onClose();
  }

  /// Generates and assigns a CSPRNG 6-digit Care ID with bounded retry on
  /// database UNIQUE constraint conflict (23505) to avoid TOCTOU races.
  Future<String> generateAndAssignCareId(String userId) async {
    for (int attempt = 0; attempt < _maxCareIdAttempts; attempt++) {
      final candidate = (100000 + _secureRandom.nextInt(900000)).toString();
      try {
        await supabase
            .from('users')
            .update({'care_id': candidate})
            .eq('id', userId);
        return candidate;
      } on PostgrestException catch (e) {
        if (e.code == '23505') {
          continue; // collision under UNIQUE(care_id) — retry with fresh CSPRNG value
        }
        rethrow;
      }
    }
    throw Exception('Could not generate a unique Care ID. Please try again.');
  }

  /// Linking multi-caregiver to care receiver arch
  Future<void> linkToReceiver() async {
    final careIdInput = careIdController.text.trim();

    if (careIdInput.isEmpty) {
      Get.snackbar(
        'Error',
        'Please enter a Care ID.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    isLoading.value = true;

    try {
      final caregiverId = supabase.auth.currentUser?.id;
      if (caregiverId == null) throw "Authentication error. Please log in again.";

      final receiverResponse = await supabase
          .from('users')
          .select('id')
          .eq('care_id', careIdInput)
          .maybeSingle();

      if (receiverResponse == null) {
        throw "Invalid Care ID. No such care receiver found.";
      }

      final receiverId = receiverResponse['id'];

      final existing = await supabase
          .from('care_links')
          .select('caregiver_id')
          .eq('caregiver_id', caregiverId)
          .eq('receiver_id', receiverId)
          .limit(1);

      if (existing.isNotEmpty) {
        throw "You are already linked with this person.";
      }

      await supabase.from('care_links').insert({
        'caregiver_id': caregiverId,
        'receiver_id': receiverId,
      });

      careIdController.clear();

      Get.snackbar(
        'Success!',
        'You are now connected.',
        backgroundColor: Colors.green,
        colorText: Colors.white,
      );

      Get.offAll(() => const MainScaffold());
    } catch (e) {
      Get.snackbar(
        'Error',
        e.toString().replaceAll('Exception: ', ''),
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      isLoading.value = false;
    }
  }
}
