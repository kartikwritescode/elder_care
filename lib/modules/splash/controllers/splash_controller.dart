import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/services/app_update_service.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/crash_reporter.dart';
import '../../auth/controllers/auth_controller.dart';
import '../../auth/views/login_screen.dart';

class SplashController extends GetxController {
  final supabase = Supabase.instance.client;
  final AuthController authController = Get.find<AuthController>();

  @override
  void onReady() {
    super.onReady();
    _initApp();
  }

  Future<void> _initApp() async {
    await Future.delayed(const Duration(seconds: 2)); // Show logo nicely

    final blockedByUpdate = await AppUpdateService.checkAndPromptIfNeeded();
    if (blockedByUpdate) return;

    try {
      debugPrint("[SPLASH] Checking saved session...");
      if (authController.isPasswordRecovery.value) {
        debugPrint("[SPLASH] Password recovery active → skipping auto-redirect");
        return;
      }
      final session = supabase.auth.currentSession;

      if (session == null) {
        debugPrint("[SPLASH] No session found → go to Login");
        return Get.offAll(() => LoginScreen());
      }

      debugPrint("[SPLASH] Session found for user ${session.user.id}. Validating session…");
      await CrashReporter.setUserId(session.user.id);

      bool isOfflineOrNetworkError = false;
      bool isAuthInvalid = false;
      try {
        await supabase.auth.refreshSession().timeout(const Duration(seconds: 10));
      } on AuthException catch (authErr) {
        debugPrint("[SPLASH] Session revoked/invalid: ${authErr.message}");
        final status = int.tryParse(authErr.statusCode ?? '');
        if (status != null && status >= 500) {
          isOfflineOrNetworkError = true;
        } else {
          isAuthInvalid = true;
        }
      } catch (refreshErr) {
        final msg = refreshErr.toString().toLowerCase();
        final looksOffline = msg.contains('socketexception') ||
            msg.contains('timeout') ||
            msg.contains('failed host lookup') ||
            msg.contains('network');
        debugPrint("[SPLASH] Session refresh warning (offline=$looksOffline): $refreshErr");
        if (looksOffline) {
          isOfflineOrNetworkError = true;
        } else {
          isAuthInvalid = true;
        }
      }

      if (authController.isPasswordRecovery.value) {
        debugPrint("[SPLASH] Password recovery active after refresh → staying on NewPasswordScreen");
        return;
      }

      if (isAuthInvalid) {
        await authController.performLogoutCleanup(userId: session.user.id);
        try {
          await supabase.auth.signOut();
        } catch (_) {}
        return Get.offAll(() => LoginScreen());
      }

      // Check if user has cached profile
      final cachedProfile = CacheService.instance.get(
        CacheService.userKey(session.user.id, 'profile'),
      );

      // If refresh succeeded OR we have a valid cached session/profile (offline launch):
      if (!isOfflineOrNetworkError || cachedProfile != null) {
        await authController.fetchRoleAndNavigate(session.user.id);
      } else {
        // Corrupted session with no cached profile
        await authController.performLogoutCleanup(userId: session.user.id);
        try {
          await supabase.auth.signOut();
        } catch (_) {}
        Get.offAll(() => LoginScreen());
      }
    } catch (e) {
      debugPrint("[SPLASH] Fatal init error: $e");
      Get.offAll(() => LoginScreen());
    }
  }
}

