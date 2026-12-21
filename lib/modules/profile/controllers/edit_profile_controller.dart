import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/services/cloudinary_service.dart';
import '../../auth/controllers/auth_controller.dart';

class EditProfileController extends GetxController {
  final AuthController authController = Get.find<AuthController>();

  // Text controllers
  final nameController = TextEditingController();
  final emailController = TextEditingController();
  final phoneController = TextEditingController();

  // Country code (default India)
  final selectedCountryCode = "+91".obs;

  // UI state
  final isLoading = false.obs;

  // Image handling
  final selectedImage = Rxn<File>();
  final imagePreview = "".obs;

  @override
  void onInit() {
    super.onInit();

    final user = authController.user.value;

    nameController.text = user?.fullName ?? "";
    emailController.text = user?.email ?? "";
    imagePreview.value = user?.profileImage ?? "";

    // Load phone number if exists (avoid greedy country-code corruption).
    if (user?.phone != null && user!.phone!.isNotEmpty) {
      final phone = user.phone!.trim();
      if (phone.startsWith('+')) {
        // Common 1/2/3-digit prefixes: prefer exact known match for +1/+7, then 2-digit (+91,+44,...).
        final match = RegExp(r'^(\+(?:1|7|\d{2}))(\d{7,})$').firstMatch(phone) ??
            RegExp(r'^(\+\d{1,3})(\d+)$').firstMatch(phone);
        if (match != null) {
          selectedCountryCode.value = match.group(1)!;
          phoneController.text = match.group(2)!;
        } else {
          phoneController.text = phone.replaceFirst('+', '');
        }
      } else {
        phoneController.text = phone;
      }
    }
  }

  @override
  void onClose() {
    nameController.dispose();
    emailController.dispose();
    phoneController.dispose();
    super.onClose();
  }

  // ---------------------------------------------------------
  // PICK IMAGE (ImagePicker — avoids file_picker CVE-2026-38093)
  // ---------------------------------------------------------
  Future<void> pickImage() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 1024,
      maxHeight: 1024,
      imageQuality: 85,
    );

    if (picked != null && picked.path.isNotEmpty) {
      final file = File(picked.path);
      selectedImage.value = file;
      imagePreview.value = file.path;
    }
  }

  // ---------------------------------------------------------
  // SAVE PROFILE CHANGES
  // ---------------------------------------------------------
  Future<void> saveProfileChanges() async {
    if (isLoading.value) return;
    isLoading.value = true;

    try {
      final uid = authController.user.value?.id;
      if (uid == null) {
        Get.snackbar("Error", "User not found");
        return;
      }

      final newName = nameController.text.trim();
      final newEmail = emailController.text.trim();
      final phone = phoneController.text.trim();

      // Phone validation
      if (phone.isNotEmpty && phone.length < 8) {
        Get.snackbar(
          "Invalid phone number",
          "Please enter a valid phone number",
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }

      final fullPhone = phone.isEmpty
          ? null
          : "${selectedCountryCode.value}$phone";

      final oldProfileUrl = authController.user.value?.profileImage;
      String? profileUrl = oldProfileUrl;
      bool uploadedNewImage = false;
      CloudinaryDeleteSignature? pendingOldDelete;

      // Upload new image if selected (old image is only deleted AFTER DB update succeeds).
      if (selectedImage.value != null) {
        final uploadedUrl = await CloudinaryService.uploadImage(
          selectedImage.value!,
        );

        if (uploadedUrl == null) {
          Get.snackbar("Error", "Image upload failed");
          return;
        }

        profileUrl = uploadedUrl;
        uploadedNewImage = true;

        // Authorize old avatar deletion before overwriting profile_image so
        // ownership verification also succeeds for legacy avatars.
        final oldPublicId = CloudinaryService.extractPublicId(oldProfileUrl);
        if (oldPublicId != null && oldProfileUrl != profileUrl) {
          pendingOldDelete =
              await CloudinaryService.requestDeleteSignature(oldPublicId);
        }
      }

      // Update user table
      await Supabase.instance.client.from("users").update({
        "full_name": newName,
        "profile_image": profileUrl,
        "phone": fullPhone,
      }).eq("id", uid);

      // Update auth email only if changed and valid (avoid desyncing public.users.email before confirmation).
      if (newEmail != authController.user.value?.email && newEmail.contains('@')) {
        await Supabase.instance.client.auth.updateUser(
          UserAttributes(email: newEmail),
        );
      }

      // Delete old Cloudinary avatar ONLY after Supabase persisted the new URL.
      if (uploadedNewImage && pendingOldDelete != null) {
        unawaited(CloudinaryService.deleteWithSignature(pendingOldDelete));
      }

      // Update local user model and persist cache.
      final u = authController.user.value;
      if (u != null) {
        u.fullName = newName;
        u.profileImage = profileUrl;
        u.phone = fullPhone;
        authController.user.refresh();
        await authController.userRepo.cacheUser(u);
      }

      Get.back();
      Get.snackbar("Success", "Profile updated successfully");

    } catch (e) {
      debugPrint("saveProfileChanges error: $e");
      Get.snackbar("Error", "Something went wrong");
    } finally {
      isLoading.value = false;
    }
  }
}
