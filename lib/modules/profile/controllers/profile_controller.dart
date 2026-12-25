import 'dart:async';
import 'dart:io';

import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/profile/views/edit_profile_screen.dart';
import 'package:elder_care/modules/profile/views/help_support_screen.dart';
import 'package:elder_care/modules/profile/views/linked_users_screen.dart';
import 'package:elder_care/modules/profile/views/policies_screen.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/repositories/user_repository.dart';
import '../../../core/services/app_logger.dart';
import '../../../app/utils/app_snackbar.dart';
import '../../../core/services/cloudinary_service.dart';
import 'edit_profile_controller.dart';

class ProfileController extends GetxController {
  final AuthController authController = Get.find<AuthController>();
  final SupabaseClient supabase = Supabase.instance.client;

  final RxBool isUploading = false.obs;
  final RxString appVersion = ''.obs;
  final ImagePicker _picker = ImagePicker();

  @override
  void onInit() {
    super.onInit();
    _loadAppVersion();
  }

  Future<void> _loadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!isClosed) {
        appVersion.value = '${info.version}+${info.buildNumber}';
      }
    } catch (e) {
      debugPrint('PackageInfo error: $e');
    }
  }

  /// Pick + Upload to Cloudinary + Update Supabase user table
  Future<void> pickAndUploadImage() async {
    if (isUploading.value) return;
    isUploading.value = true;
    String? newlyUploadedUrl;
    bool dbUpdateSucceeded = false;

    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 85,
      );
      if (picked == null) return;

      final File imageFile = File(picked.path);
      final validationError = CloudinaryService.validateImageFile(imageFile);
      if (validationError != null) {
        AppSnackbar.show(
          "Invalid Image",
          validationError,
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.white,
        );
        return;
      }

      final oldProfileUrl = authController.user.value?.profileImage;
      final url = await CloudinaryService.uploadImage(imageFile);

      if (url == null) {
        AppSnackbar.show(
          "Upload Failed",
          "Could not upload image",
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.white,
        );
        return;
      }
      newlyUploadedUrl = url;

      // Request old avatar delete signature before overwriting DB URL so
      // server-side ownership checks succeed for legacy URLs.
      CloudinaryDeleteSignature? pendingOldDelete;
      final oldPublicId = CloudinaryService.extractPublicId(oldProfileUrl);
      if (oldPublicId != null && oldProfileUrl != url) {
        pendingOldDelete =
            await CloudinaryService.requestDeleteSignature(oldPublicId);
      }

      final success = await authController.updateUserData({"profile_image": url});

      if (!success) {
        // Best-effort cleanup of the newly uploaded asset to prevent orphans.
        final newPublicId = CloudinaryService.extractPublicId(url);
        if (newPublicId != null) {
          unawaited(CloudinaryService.deleteImage(newPublicId));
        }
        AppSnackbar.show(
          "Error",
          "Failed to update profile image",
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.white,
        );
        return;
      }
      dbUpdateSucceeded = true;

      if (pendingOldDelete != null) {
        unawaited(
          CloudinaryService.deleteWithSignature(pendingOldDelete).then((ok) {
            if (!ok) {
              AppLogger.warn(
                'ProfileController',
                'Failed deleting old Cloudinary avatar: ${pendingOldDelete?.publicId}',
              );
            }
          }),
        );
      }

      final localUser = authController.user.value;
      if (localUser != null) {
        localUser.profileImage = url;
        authController.user.refresh();
      }

      AppSnackbar.show(
        "Success",
        "Profile image updated!",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.white,
      );
    } catch (e) {
      debugPrint("pickAndUploadImage error: $e");
      if (!dbUpdateSucceeded && newlyUploadedUrl != null) {
        final newPublicId = CloudinaryService.extractPublicId(newlyUploadedUrl);
        if (newPublicId != null) {
          unawaited(CloudinaryService.deleteImage(newPublicId));
        }
      }
      AppSnackbar.show(
        "Could Not Update Photo",
        "Please check your internet connection and try picking your photo again.",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.white,
      );
    } finally {
      isUploading.value = false;
    }
  }

  Future<void> refreshProfile() async {
    try {
      final uid = authController.user.value?.id;
      if (uid == null) return;

      final userRepo = Get.isRegistered<UserRepository>()
          ? Get.find<UserRepository>()
          : UserRepository();

      final updatedUser = await userRepo.getUser(uid, forceRemote: true);
      if (updatedUser != null) {
        authController.user.value = updatedUser;
      }
    } catch (e) {
      debugPrint("Profile refresh error: $e");
    }
  }

  void onEditProfileTap() {
    if (!Get.isRegistered<EditProfileController>()) {
      Get.put(EditProfileController());
    }
    Get.to(() => EditProfileScreen());
  }

  void onLinkedTap() => Get.to(() => LinkedUsersScreen());
  void onPrivacyTap() => Get.to(() => const PoliciesScreen());
  void onHelpTap() => Get.to(() => HelpSupportScreen());
  void onLogoutTap() => authController.logOut();

  Future<void> onDeleteAccountTap() async {
    final confirmController = TextEditingController();
    final canDelete = false.obs;
    confirmController.addListener(() {
      canDelete.value = confirmController.text.trim().toUpperCase() == 'DELETE';
    });

    final confirmed = await Get.dialog<bool>(
      Dialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
        ),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                "Delete Account?",
                style: GoogleFonts.nunito(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Colors.black87,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                "This permanently deletes your ElderCare account, profile, and care links. This action cannot be undone.\n\nType DELETE below to confirm.",
                textAlign: TextAlign.center,
                style: GoogleFonts.nunito(
                  fontSize: 14,
                  color: Colors.black54,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: confirmController,
                textCapitalization: TextCapitalization.characters,
                decoration: InputDecoration(
                  hintText: 'Type DELETE',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => Get.back(result: false),
                      child: Text(
                        "Cancel",
                        style: GoogleFonts.nunito(
                          color: Colors.black54,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Obx(
                      () => ElevatedButton(
                        onPressed: canDelete.value
                            ? () => Get.back(result: true)
                            : null,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.redAccent,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          "Delete",
                          style: GoogleFonts.nunito(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      barrierDismissible: true,
    );
    confirmController.dispose();

    if (confirmed == true) {
      await authController.deleteAccount(confirmed: true);
    }
  }
}
