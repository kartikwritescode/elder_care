import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../core/services/app_logger.dart';
import '../../../../core/services/cloudinary_service.dart';
import '../../auth/controllers/auth_controller.dart';

class EditProfileController extends GetxController {
  final AuthController authController = Get.find<AuthController>();

  // Text controllers
  final nameController = TextEditingController();
  final emailController = TextEditingController();
  final phoneController = TextEditingController();

  static const int maxNameLength = 100;
  static const int maxEmailLength = 254;
  static const int maxPhoneLength = 15;
  static const Duration _timeout = Duration(seconds: 15);

  /// Longest-match list of common 3-digit country codes to avoid greedy 2-digit splits.
  static const List<String> _threeDigitCodes = [
    '+971', '+972', '+973', '+974', '+975', '+976', '+977',
    '+960', '+961', '+962', '+963', '+964', '+965', '+966', '+967', '+968',
    '+880', '+886', '+855', '+856', '+852', '+853',
    '+351', '+352', '+353', '+354', '+355', '+356', '+357', '+358', '+359',
    '+370', '+371', '+372', '+373', '+374', '+375', '+376', '+377', '+378', '+380',
    '+420', '+421', '+423',
    '+211', '+212', '+213', '+216', '+218',
    '+234', '+254', '+255', '+256', '+260', '+263',
    '+502', '+503', '+504', '+505', '+506', '+507', '+591', '+593', '+595', '+598',
  ];

  // Country code (default India)
  final selectedCountryCode = "+91".obs;

  // UI state
  final isLoading = false.obs;

  // Image handling
  final selectedImage = Rxn<File>();
  final imagePreview = "".obs;

  /// Splits an E.164 phone string into `(countryCode, nationalDigits)` without
  /// corrupting 3-digit dialing codes like `+971` or `+880`.
  @visibleForTesting
  static ({String code, String number}) parsePhone(String rawPhone) {
    final phone = rawPhone.trim();
    if (!phone.startsWith('+')) {
      return (code: '+91', number: phone);
    }
    for (final code in _threeDigitCodes) {
      if (phone.startsWith(code) && phone.length > code.length) {
        return (code: code, number: phone.substring(code.length));
      }
    }
    final match = RegExp(r'^(\+(?:1|7|\d{2}))(\d{7,})$').firstMatch(phone) ??
        RegExp(r'^(\+\d{1,3})(\d+)$').firstMatch(phone);
    if (match != null) {
      return (code: match.group(1)!, number: match.group(2)!);
    }
    return (code: '+91', number: phone.replaceFirst('+', ''));
  }

  @override
  void onInit() {
    super.onInit();

    final user = authController.user.value;

    nameController.text = user?.fullName ?? "";
    emailController.text = user?.email ?? "";
    imagePreview.value = user?.profileImage ?? "";

    // Load phone number if exists (avoid greedy country-code corruption).
    if (user?.phone != null && user!.phone!.isNotEmpty) {
      final parsed = parsePhone(user.phone!);
      selectedCountryCode.value = parsed.code;
      phoneController.text = parsed.number;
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
    try {
      final picker = ImagePicker();
      final picked = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 85,
      );

      if (isClosed) return;
      if (picked != null && picked.path.isNotEmpty) {
        final file = File(picked.path);
        final validationError = CloudinaryService.validateImageFile(file);
        if (validationError != null) {
          AppSnackbar.show(
            "Invalid Image",
            validationError,
            snackPosition: SnackPosition.BOTTOM,
          );
          return;
        }
        selectedImage.value = file;
        imagePreview.value = file.path;
      }
    } catch (e) {
      debugPrint("pickImage error: $e");
      if (!isClosed) {
        AppSnackbar.show(
          "Image Error",
          "Could not open photo picker. Please check permissions and try again.",
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    }
  }

  // ---------------------------------------------------------
  // SAVE PROFILE CHANGES
  // ---------------------------------------------------------
  Future<void> saveProfileChanges() async {
    if (isLoading.value) return;
    isLoading.value = true;

    String? newlyUploadedUrl;
    bool dbUpdateSucceeded = false;

    try {
      final uid = authController.user.value?.id;
      if (uid == null) {
        AppSnackbar.show("Error", "User not found");
        return;
      }

      final newName = nameController.text.trim();
      final newEmail = emailController.text.trim();
      final phone = phoneController.text.trim();

      if (newName.isEmpty) {
        AppSnackbar.show(
          "Invalid name",
          "Please enter your full name.",
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }
      if (newName.length > maxNameLength) {
        AppSnackbar.show(
          "Invalid name",
          "Name must be $maxNameLength characters or fewer.",
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }

      if (newEmail.isEmpty ||
          newEmail.length > maxEmailLength ||
          !AuthController.isValidEmail(newEmail)) {
        AppSnackbar.show(
          "Invalid email",
          "Please enter a valid email address.",
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }

      // Phone validation: digits only, 7–15 digits when provided.
      if (phone.isNotEmpty && !RegExp(r'^\d{7,15}$').hasMatch(phone)) {
        AppSnackbar.show(
          "Invalid phone number",
          "Please enter 7 to 15 digits without spaces or symbols.",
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
        final validationError =
            CloudinaryService.validateImageFile(selectedImage.value!);
        if (validationError != null) {
          AppSnackbar.show("Invalid Image", validationError);
          return;
        }

        final uploadedUrl = await CloudinaryService.uploadImage(
          selectedImage.value!,
        );

        if (uploadedUrl == null) {
          AppSnackbar.show("Error", "Image upload failed");
          return;
        }

        profileUrl = uploadedUrl;
        newlyUploadedUrl = uploadedUrl;
        uploadedNewImage = true;

        // Authorize old avatar deletion before overwriting profile_image so
        // ownership verification also succeeds for legacy avatars.
        final oldPublicId = CloudinaryService.extractPublicId(oldProfileUrl);
        if (oldPublicId != null && oldProfileUrl != profileUrl) {
          pendingOldDelete =
              await CloudinaryService.requestDeleteSignature(oldPublicId);
        }
      }

      // Update user table via UserRepository and verify affected row (prevents silent 0-row RLS corruption).
      final ok = await authController.userRepo
          .updateUser(uid, {
            "full_name": newName,
            "profile_image": profileUrl,
            "phone": fullPhone,
          })
          .timeout(_timeout);
      if (!ok) {
        AppLogger.warn(
          'EditProfileController',
          'users.update affected 0 rows for uid=$uid (check RLS policy)',
        );
        throw StateError('Profile update affected 0 rows');
      }
      dbUpdateSucceeded = true;

      // Delete old Cloudinary avatar ONLY after Supabase persisted the new URL.
      if (uploadedNewImage && pendingOldDelete != null) {
        unawaited(
          CloudinaryService.deleteWithSignature(pendingOldDelete).then((ok) {
            if (!ok) {
              AppLogger.warn(
                'EditProfileController',
                'Failed deleting old Cloudinary avatar: ${pendingOldDelete?.publicId}',
              );
            }
          }),
        );
      }

      // Update local user model and persist cache right away.
      final u = authController.user.value;
      if (u != null) {
        u.fullName = newName;
        u.profileImage = profileUrl;
        u.phone = fullPhone;
        authController.user.refresh();
        await authController.userRepo.cacheUser(u);
      }

      // Update auth email separately so a failed/pending email confirmation
      // never rolls back or desyncs already-saved profile fields.
      String? emailUpdateError;
      bool emailChangeRequested = false;
      if (newEmail != authController.user.value?.email) {
        try {
          await Supabase.instance.client.auth
              .updateUser(UserAttributes(email: newEmail))
              .timeout(_timeout);
          emailChangeRequested = true;
        } catch (e) {
          debugPrint("auth.updateUser(email) failed: $e");
          emailUpdateError =
              "Profile saved, but email change could not be requested.";
        }
      }

      if (!isClosed) {
        Get.back();
      }
      if (emailUpdateError != null) {
        AppSnackbar.show("Partial Update", emailUpdateError);
      } else if (emailChangeRequested) {
        AppSnackbar.show(
          "Success",
          "Profile updated. Please confirm your new email from your inbox.",
        );
      } else {
        AppSnackbar.show("Success", "Profile updated successfully");
      }
    } catch (e) {
      debugPrint("saveProfileChanges error: $e");
      if (!dbUpdateSucceeded && newlyUploadedUrl != null) {
        final newPublicId = CloudinaryService.extractPublicId(newlyUploadedUrl);
        if (newPublicId != null) {
          unawaited(CloudinaryService.deleteImage(newPublicId));
        }
      }
      AppSnackbar.show("Error", "Could not save profile changes. Please try again.");
    } finally {
      isLoading.value = false;
    }
  }
}
