import 'dart:async';
import 'package:elder_care/app/utils/app_snackbar.dart';
import 'package:elder_care/modules/dashboard/views/main_scaffold.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/models/user_model.dart';
import '../../../core/repositories/care_link_repository.dart';
import '../../../core/repositories/user_repository.dart';
import '../../../core/services/alarm_sync_service.dart';
import '../../../core/services/app_image_cache_manager.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/device_identity_service.dart';
import '../../../core/services/emergency_alert_service.dart';
import '../../../core/services/location_realtime_manager.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../../core/services/native_geofence_service.dart';
import '../../../core/services/notification_service.dart';
import '../../care_receiver/controllers/activity_controller.dart';
import '../../care_receiver/controllers/reciever_location_controller.dart';
import '../../caregiver/controllers/location_controller.dart';
import '../../chat/controllers/chat_controller.dart';
import '../../chat/views/direct_chat.dart';
import '../../profile/controllers/edit_profile_controller.dart';
import '../../profile/controllers/help_support_controller.dart';
import '../../profile/controllers/linked_users_controller.dart';
import '../../splash/controllers/splash_controller.dart';

import '../../care_receiver/controllers/carereceiver_dashboard_controller.dart';
import '../../care_receiver/controllers/schedule_controller.dart';
import '../../caregiver/controllers/caregiver_dashboard_controller.dart';
import '../../care_receiver/views/care_id_display_screen.dart';
import '../../caregiver/views/care_link_screen.dart';
import '../../caregiver/controllers/care_link_controller.dart';
import '../../dashboard/controllers/nav_controller.dart';
import '../../events/controllers/events_controller.dart';
import '../../profile/controllers/profile_controller.dart';
import '../../tasks/controllers/task_controller.dart';
import '../views/login_screen.dart';
import '../views/new_password_screen.dart';
import '../views/role_selection_screen.dart';

class AuthController extends GetxController {
  final SupabaseClient? _supabaseOverride;
  final bool _autoInitListener;

  AuthController({
    SupabaseClient? supabase,
    bool autoInitListener = true,
  })  : _supabaseOverride = supabase,
        _autoInitListener = autoInitListener;

  SupabaseClient get supabase => _supabaseOverride ?? Supabase.instance.client;

  UserRepository get userRepo => Get.isRegistered<UserRepository>()
      ? Get.find<UserRepository>()
      : UserRepository();

  // Observables
  final Rx<UserModel?> user = Rx<UserModel?>(null);
  final isLoading = false.obs;
  final wrongPassword = false.obs;
  final isPasswordVisible = false.obs;

  /// Preserved across cold-start so SplashController never redirects over NewPasswordScreen.
  final RxBool isPasswordRecovery = false.obs;

  // Text controllers
  final nameController = TextEditingController();
  final emailController = TextEditingController();
  final passwordController = TextEditingController();
  final confirmPasswordController = TextEditingController();

  StreamSubscription<AuthState>? _authSubscription;
  bool _isCleaningUpLogout = false;
  bool _isLoggingOut = false;
  bool _isSigningUp = false;
  bool _isLoggingIn = false;
  bool _isOAuthInFlight = false;
  bool _isUpdatingRole = false;
  DateTime? _lastDeviceCheckAt;
  static const Duration _deviceResumeCheckCooldown = Duration(seconds: 15);
  static const String supersededDeviceMessage =
      "Signed in on another device. Please log in again if this wasn't you.";

  /// Returns `true` when [remoteActiveDeviceId] is present and does not match
  /// [localDeviceId], indicating another physical device took over the account.
  @visibleForTesting
  static bool isSupersededByAnotherDevice({
    required String? remoteActiveDeviceId,
    required String localDeviceId,
  }) {
    final remote = remoteActiveDeviceId?.trim();
    if (remote == null || remote.isEmpty) return false;
    return remote.toLowerCase() != localDeviceId.trim().toLowerCase();
  }

  /// Claims the single active-device slot for [userId] on explicit login/signup
  /// and best-effort revokes refresh tokens on any other devices.
  Future<bool> claimActiveDeviceForLogin(
    String userId, {
    bool revokeOtherSessions = true,
  }) async {
    try {
      final deviceId = await DeviceIdentityService.getOrCreateDeviceId();
      await supabase
          .rpc('claim_active_device', params: {'p_device_id': deviceId})
          .timeout(const Duration(seconds: 10));

      if (revokeOtherSessions) {
        try {
          await supabase.auth
              .signOut(scope: SignOutScope.others)
              .timeout(const Duration(seconds: 10));
        } catch (e) {
          if (kDebugMode) {
            debugPrint('[AuthController] signOut(others) warning: $e');
          }
        }
      }
      return true;
    } on PostgrestException catch (e) {
      if (NotificationService.isMissingSingleDeviceSchema(e)) {
        if (kDebugMode) {
          debugPrint('[AuthController] claim_active_device RPC not deployed yet; skipping.');
        }
        return false;
      }
      if (kDebugMode) {
        debugPrint('[AuthController] claim_active_device error: ${e.code}');
      }
      return false;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AuthController] claim_active_device warning: $e');
      }
      return false;
    }
  }

  Future<void> _handleSupersededDevice(String userId) async {
    if (_isLoggingOut || _isCleaningUpLogout) return;
    _isLoggingOut = true;
    try {
      await performLogoutCleanup(userId: userId);
      try {
        await supabase.auth
            .signOut(scope: SignOutScope.local)
            .timeout(const Duration(seconds: 10));
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[AuthController] local signOut warning: $e');
        }
      }
      Get.offAll(() => LoginScreen());
      AppSnackbar.show(
        'Session Ended',
        supersededDeviceMessage,
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
        duration: const Duration(seconds: 6),
      );
    } finally {
      _isLoggingOut = false;
    }
  }

  /// Checks on app resume whether another device has claimed this account.
  /// Throttled to avoid redundant reads during rapid lifecycle transitions.
  Future<void> checkActiveDeviceOnResume() async {
    if (_isLoggingOut || _isCleaningUpLogout || isPasswordRecovery.value) return;
    final currentUid = supabase.auth.currentUser?.id;
    if (currentUid == null || currentUid.isEmpty) return;

    final now = DateTime.now();
    if (_lastDeviceCheckAt != null &&
        now.difference(_lastDeviceCheckAt!) < _deviceResumeCheckCooldown) {
      return;
    }
    _lastDeviceCheckAt = now;

    try {
      final localDeviceId = await DeviceIdentityService.getOrCreateDeviceId();
      final row = await supabase
          .from('users')
          .select('active_device_id')
          .eq('id', currentUid)
          .maybeSingle()
          .timeout(const Duration(seconds: 10));
      if (row == null) return;
      final remoteActiveDeviceId = row['active_device_id']?.toString();
      if (remoteActiveDeviceId == null || remoteActiveDeviceId.trim().isEmpty) {
        await claimActiveDeviceForLogin(currentUid, revokeOtherSessions: false);
        return;
      }
      if (isSupersededByAnotherDevice(
        remoteActiveDeviceId: remoteActiveDeviceId,
        localDeviceId: localDeviceId,
      )) {
        await _handleSupersededDevice(currentUid);
      }
    } on PostgrestException catch (e) {
      if (!NotificationService.isMissingSingleDeviceSchema(e) && kDebugMode) {
        debugPrint('[AuthController] active device check failed: ${e.code}');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AuthController] active device resume warning: $e');
      }
    }
  }

  static final RegExp _emailRegex =
      RegExp(r'^[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}$');

  /// Validates email addresses including `+` tags and modern TLDs (e.g. `.health`).
  static bool isValidEmail(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > 254) return false;
    return _emailRegex.hasMatch(trimmed);
  }

  /// Validates password strength consistently across SignUp and Reset flows.
  /// Returns an error message string, or `null` when valid.
  static String? validatePassword(String? raw) {
    final value = (raw ?? '').trim();
    if (value.isEmpty) return 'Please enter your password';
    if (value.length < 8) return 'Password must be at least 8 characters';
    if (value.length > 128) return 'Password must be 128 characters or fewer';
    const weakDefaults = {
      '12345678',
      '123456789',
      '1234567890',
      'password',
      'password1',
      'qwerty123',
      'abcdefgh',
    };
    if (weakDefaults.contains(value.toLowerCase()) ||
        RegExp(r'^(.)\1+$').hasMatch(value)) {
      return 'Please choose a stronger password';
    }
    return null;
  }

  static StreamSubscription<AuthState>? _earlyAuthErrorSub;
  static String? _pendingAuthStreamErrorMessage;

  static String _friendlyAuthError(Object e) {
    final raw = e.toString().replaceAll('Exception: ', '');
    final lower = raw.toLowerCase();
    if (lower.contains('code verifier') || lower.contains('pkce')) {
      return 'Sign-in could not be completed in this app. If another copy of ElderCare is installed, please remove it and try signing in again.';
    }
    if (lower.contains('already registered') || lower.contains('user_already_exists')) {
      return 'An account with this email already exists.';
    }
    if (lower.contains('invalid login credentials') ||
        lower.contains('invalid email or password')) {
      return 'Invalid email or password.';
    }
    if (lower.contains('email not confirmed')) {
      return 'Please verify your email address before logging in.';
    }
    if (lower.contains('otp_expired') || lower.contains('expired')) {
      return 'This link has expired. Please request a new one.';
    }
    if (lower.contains('rate limit') || lower.contains('429')) {
      return 'Too many attempts. Please wait a moment and try again.';
    }
    if (lower.contains('timeout') || lower.contains('socketexception')) {
      return 'Network error. Please check your connection and try again.';
    }
    return 'Authentication failed. Please try again.';
  }

  /// Formats errors emitted on Supabase's `onAuthStateChange` stream (such as
  /// PKCE code verifier mismatch when a duplicate app package intercepts an
  /// OAuth callback deep link).
  @visibleForTesting
  static String friendlyAuthStreamError(Object error) {
    return _friendlyAuthError(error);
  }

  /// Returns true when an error emitted by Supabase's auth state stream is a
  /// transient background refresh / network failure rather than a user-facing
  /// sign-in or PKCE failure.
  @visibleForTesting
  static bool isTransientAuthStreamError(Object error) {
    if (error is AuthRetryableFetchException) return true;
    final lower = error.toString().toLowerCase();
    return lower.contains('upstream request timeout') ||
        lower.contains('statuscode: 502') ||
        lower.contains('statuscode: 503') ||
        lower.contains('statuscode: 504') ||
        lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('timeoutexception');
  }

  /// Installs a lightweight early listener right after `Supabase.initialize()`
  /// so cold-start OAuth deep-link errors are buffered instead of becoming
  /// unhandled stream exceptions before [AuthController] mounts.
  static void installEarlyAuthErrorGuard(SupabaseClient client) {
    _earlyAuthErrorSub?.cancel();
    _earlyAuthErrorSub = client.auth.onAuthStateChange.listen(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (kDebugMode) {
          debugPrint('[AuthController] Early auth stream error: $error');
        }
        if (!isTransientAuthStreamError(error)) {
          _pendingAuthStreamErrorMessage = friendlyAuthStreamError(error);
        }
      },
    );
  }

  /// Handles errors emitted by `supabase.auth.onAuthStateChange`.
  @visibleForTesting
  void handleAuthStreamError(Object error, StackTrace stackTrace) {
    if (kDebugMode) {
      debugPrint('[AuthController] Auth stream error: $error');
    }
    final wasOAuthInFlight = _isOAuthInFlight;
    _isOAuthInFlight = false;
    isLoading.value = false;
    if (isTransientAuthStreamError(error) && !wasOAuthInFlight) {
      return;
    }
    AppSnackbar.show(
      'Sign-In Error',
      friendlyAuthStreamError(error),
      snackPosition: SnackPosition.BOTTOM,
      backgroundColor: Colors.red,
      colorText: Colors.white,
      duration: const Duration(seconds: 6),
    );
  }

  /// Builds a privacy-safe DiceBear avatar URL seeded with the user's opaque UUID
  /// instead of exposing raw email addresses (EL-024).
  static String defaultAvatarUrl(String userId) {
    final safeSeed = Uri.encodeComponent(userId);
    return 'https://api.dicebear.com/6.x/pixel-art/png?seed=$safeSeed';
  }

  @override
  void onInit() {
    super.onInit();
    if (_autoInitListener) {
      initAuthListener();
    }
  }

  @override
  void onClose() {
    _authSubscription?.cancel();
    nameController.dispose();
    emailController.dispose();
    passwordController.dispose();
    confirmPasswordController.dispose();
    super.onClose();
  }

  // AUTH STATE LISTENER

  void initAuthListener() {
    _earlyAuthErrorSub?.cancel();
    _earlyAuthErrorSub = null;
    _authSubscription?.cancel();

    final pendingErr = _pendingAuthStreamErrorMessage;
    if (pendingErr != null) {
      _pendingAuthStreamErrorMessage = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        AppSnackbar.show(
          'Sign-In Error',
          pendingErr,
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.red,
          colorText: Colors.white,
          duration: const Duration(seconds: 6),
        );
      });
    }

    _authSubscription = supabase.auth.onAuthStateChange.listen((event) async {
      final authEvent = event.event;
      final session = event.session;

      debugPrint("🔥 Auth Event: $authEvent");

      // Password recovery deep link: persist flag so SplashController yields.
      if (authEvent == AuthChangeEvent.passwordRecovery) {
        isPasswordRecovery.value = true;
        debugPrint("🔐 Password recovery deep link detected!");
        Get.offAll(() => NewPasswordScreen());
        return;
      }

      // Handle sign in centrally (skip during explicit signup or active password recovery).
      if (authEvent == AuthChangeEvent.signedIn && session != null) {
        if (isPasswordRecovery.value || _isSigningUp) {
          debugPrint("Skipping signedIn navigation (recovery=${isPasswordRecovery.value}, signingUp=$_isSigningUp)");
          return;
        }
        try {
          await insertUserIfNew(session.user);
          await fetchRoleAndNavigate(session.user.id, claimDevice: true);
        } catch (e) {
          debugPrint("Error handling signedIn event: $e");
          AppSnackbar.show(
            'Sign-In Error',
            _friendlyAuthError(e),
            snackPosition: SnackPosition.BOTTOM,
            backgroundColor: Colors.red,
            colorText: Colors.white,
          );
        }
        return;
      }

      // Handle sign out (skip duplicate cleanup/navigation if logOut() already runs it).
      if (authEvent == AuthChangeEvent.signedOut) {
        isPasswordRecovery.value = false;
        if (_isLoggingOut) {
          debugPrint("Skipping signedOut listener cleanup (manual logOut in progress)");
          return;
        }
        debugPrint("User signed out via listener");
        await performLogoutCleanup();
        Get.offAll(() => LoginScreen());
      }
    }, onError: handleAuthStreamError);
  }

  // 👤 SIGN UP

  Future<void> signUp() async {
    if (_isSigningUp) return;
    _isSigningUp = true;
    isLoading.value = true;
    try {
      final email = emailController.text.trim();
      final password = passwordController.text.trim();
      final fullName = nameController.text.trim();

      final response = await supabase.auth.signUp(
        email: email,
        password: password,
        data: {
          'full_name': fullName,
        },
      );

      if (response.user == null) {
        throw 'Sign up failed. Please try again.';
      }

      // When email confirmation is enabled, session is null until the user verifies.
      // Do not attempt authenticated DB writes before a session exists; insertUserIfNew
      // will create the profile row automatically on first confirmed sign-in.
      if (response.session == null) {
        nameController.clear();
        emailController.clear();
        passwordController.clear();
        confirmPasswordController.clear();

        AppSnackbar.show(
          'Verify Your Email',
          'A confirmation link has been sent to $email. Please verify your email and log in.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: const Color(0xFF7AB7A7),
          colorText: Colors.white,
          duration: const Duration(seconds: 5),
        );
        Get.offAll(() => LoginScreen());
        return;
      }

      await supabase.from('users').upsert({
        'id': response.user!.id,
        'email': email,
        'full_name': fullName,
        'profile_image': defaultAvatarUrl(response.user!.id),
      });

      final careLinkController = Get.isRegistered<CareLinkController>()
          ? Get.find<CareLinkController>()
          : Get.put(CareLinkController(), permanent: true);
      try {
        await careLinkController.generateAndAssignCareId(response.user!.id);
      } catch (careIdErr) {
        debugPrint("Initial care_id assignment failed (will retry on navigation): $careIdErr");
      }

      await claimActiveDeviceForLogin(response.user!.id);
      unawaited(NotificationService.syncFcmToken(force: true));

      nameController.clear();
      emailController.clear();
      passwordController.clear();
      confirmPasswordController.clear();

      Get.offAll(() => RoleSelectionView());
    } catch (e) {
      AppSnackbar.show(
        'Error',
        _friendlyAuthError(e),
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      _isSigningUp = false;
      isLoading.value = false;
    }
  }

  // 🔐 LOGIN (EMAIL + PASSWORD)

  Future<void> logIn() async {
    if (_isLoggingIn || isLoading.value) return;
    _isLoggingIn = true;
    isLoading.value = true;
    wrongPassword.value = false;

    try {
      final response = await supabase.auth
          .signInWithPassword(
            email: emailController.text.trim(),
            password: passwordController.text.trim(),
          )
          .timeout(const Duration(seconds: 20));

      if (response.user == null) {
        wrongPassword.value = true;
        throw 'Invalid email or password.';
      }

      wrongPassword.value = false;
      isPasswordRecovery.value = false;
      emailController.clear();
      passwordController.clear();
    } catch (e) {
      final message = e.toString();

      if (message.contains("Invalid login credentials") ||
          message.contains("Invalid email or password")) {
        wrongPassword.value = true;
      }

      AppSnackbar.show(
        'Error',
        _friendlyAuthError(e),
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      _isLoggingIn = false;
      isLoading.value = false;
    }
  }

  // 🤳 GOOGLE LOGIN

  Future<void> signInWithGoogle() async {
    if (_isOAuthInFlight || isLoading.value) return;
    _isOAuthInFlight = true;
    isLoading.value = true;
    try {
      final launched = await supabase.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: 'io.supabase.flutter://login-callback/',
        authScreenLaunchMode: LaunchMode.externalApplication,
      );
      if (!launched) {
        AppSnackbar.show(
          "Login Cancelled",
          "Google sign-in was cancelled or could not be opened.",
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    } catch (e) {
      debugPrint("Google Login Error: $e");
      AppSnackbar.show(
        "Login Error",
        "Unable to sign in with Google. Please try again.",
        backgroundColor: Colors.red,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
    } finally {
      _isOAuthInFlight = false;
      isLoading.value = false;
    }
  }

  // 📘 FACEBOOK LOGIN

  Future<void> signInWithFacebook() async {
    if (_isOAuthInFlight || isLoading.value) return;
    _isOAuthInFlight = true;
    isLoading.value = true;
    try {
      final launched = await supabase.auth.signInWithOAuth(
        OAuthProvider.facebook,
        redirectTo: 'io.supabase.flutter://login-callback/',
        authScreenLaunchMode: LaunchMode.externalApplication,
      );
      if (!launched) {
        AppSnackbar.show(
          "Login Cancelled",
          "Facebook sign-in was cancelled or could not be opened.",
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    } catch (_) {
      AppSnackbar.show(
        "Login Error",
        "Unable to sign in with Facebook. Please try again.",
        backgroundColor: Colors.red,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
    } finally {
      _isOAuthInFlight = false;
      isLoading.value = false;
    }
  }

  // 🔧 Insert user in DB if it's first login via OAuth / confirmed signup

  Future<void> insertUserIfNew(User authUser) async {
    final existing = await supabase
        .from('users')
        .select('id')
        .eq('id', authUser.id)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));

    if (existing == null) {
      await supabase.from('users').insert({
        'id': authUser.id,
        'email': authUser.email,
        'full_name': authUser.userMetadata?['full_name'] ?? "Anonymous",
        'profile_image':
            authUser.userMetadata?['avatar_url'] ?? defaultAvatarUrl(authUser.id),
      }).timeout(const Duration(seconds: 15));

      final careLinkController = Get.isRegistered<CareLinkController>()
          ? Get.find<CareLinkController>()
          : Get.put(CareLinkController(), permanent: true);
      await careLinkController.generateAndAssignCareId(authUser.id);
    }
  }

  // 🚪 LOGOUT (single idempotent cleanup)

  /// Centralized, idempotent cleanup invoked by manual logout, account deletion,
  /// and [AuthChangeEvent.signedOut] to prevent leaked timers, channels, or stale data.
  ///
  /// When [isAccountDeleted] is `true`, skips authenticated server writes
  /// (`flushPendingDoseEvents` and `UPDATE users SET fcm_token = null`) because
  /// the user row no longer exists.
  Future<void> performLogoutCleanup({
    String? userId,
    bool skipPlatformCalls = false,
    bool isAccountDeleted = false,
  }) async {
    if (_isCleaningUpLogout) return;
    _isCleaningUpLogout = true;

    try {
      // Stop any ringing SOS siren immediately so it never persists onto LoginScreen.
      await EmergencyAlertService.stop();

      String? authUid;
      try {
        authUid = supabase.auth.currentUser?.id;
      } catch (_) {}
      final currentUid = userId ?? user.value?.id ?? authUid;
      final receiverIdsToClear = <String>{};
      if (Get.isRegistered<CaregiverDashboardController>()) {
        final cg = Get.find<CaregiverDashboardController>();
        if (cg.receiverId.value.isNotEmpty) {
          receiverIdsToClear.add(cg.receiverId.value);
        }
        for (final r in cg.linkedReceivers) {
          if (r.id.isNotEmpty) receiverIdsToClear.add(r.id);
        }
      }

      if (!skipPlatformCalls) {
        if (!isAccountDeleted) {
          // 0. Best-effort flush of any queued dose events before wiping alarm prefs.
          if (currentUid != null && currentUid.isNotEmpty) {
            try {
              await AlarmSyncService.flushPendingDoseEvents(
                supabase: supabase,
                userId: currentUid,
                timeout: const Duration(seconds: 4),
              );
            } catch (_) {}
          }
        }

        // 1. Stop native Android geofencing & scheduled alarms, and clear stored credentials.
        await NativeGeofenceService.clearOnLogout();
        await NativeAlarmService.clearAllAlarms();

        // 2. Close shared Realtime tracking channels & clear server/local FCM token.
        LocationRealtimeManager.instance.clearAll();
        if (isAccountDeleted) {
          await NotificationService.cancelTokenRefreshListener();
        } else {
          await NotificationService.clearTokenOnLogout(currentUid);
        }
      } else {
        LocationRealtimeManager.instance.clearAll();
      }

      // 3. Reset navigation back to home tab.
      if (Get.isRegistered<NavController>()) {
        Get.find<NavController>().reset();
      }

      // 4. Cleanly close & delete user-scoped controllers (including tagged instances).
      receiverIdsToClear.addAll(LocationController.activeTags);
      for (final rid in receiverIdsToClear) {
        if (Get.isRegistered<LocationController>(tag: rid)) {
          Get.delete<LocationController>(tag: rid, force: true);
        }
      }
      LocationController.activeTags.clear();

      final chatIds = List<String>.from(ChatController.activeChatIds);
      for (final cid in chatIds) {
        if (Get.isRegistered<ChatController>(tag: cid)) {
          final cc = Get.find<ChatController>(tag: cid);
          cc.unsubscribeRealtime();
          await cc.clearFailedMessagesCache();
          Get.delete<ChatController>(tag: cid, force: true);
        } else {
          await CacheService.instance.remove(
            CacheService.userKey(cid, 'failed_messages'),
          );
          if (currentUid != null && currentUid.isNotEmpty) {
            await CacheService.instance.remove(
              CacheService.userKey(currentUid, 'failed_messages_$cid'),
            );
          }
        }
      }
      ChatController.activeChatIds.clear();
      ChatController.currentlyVisibleChatId = null;

      if (skipPlatformCalls) {
        await NotificationService.cancelTokenRefreshListener();
      }

      if (Get.isRegistered<DirectChatResolverController>()) {
        Get.delete<DirectChatResolverController>(force: true);
      }
      if (Get.isRegistered<ReceiverLocationController>()) {
        Get.delete<ReceiverLocationController>(force: true);
      }
      if (Get.isRegistered<ActivityController>()) {
        Get.find<ActivityController>().resetState();
        Get.delete<ActivityController>(force: true);
      }

      // Reset permanent task/event/link controllers and lazy schedule controller.
      if (Get.isRegistered<CareLinkController>()) {
        Get.find<CareLinkController>().resetState();
      }
      if (Get.isRegistered<TaskController>()) {
        Get.find<TaskController>().resetState();
      }
      if (Get.isRegistered<EventsController>()) {
        Get.find<EventsController>().resetState();
      }
      if (Get.isRegistered<ScheduleController>()) {
        Get.find<ScheduleController>().resetState();
        Get.delete<ScheduleController>(force: true);
      }

      if (Get.isRegistered<EditProfileController>()) {
        Get.delete<EditProfileController>(force: true);
      }
      if (Get.isRegistered<LinkedUsersController>()) {
        Get.delete<LinkedUsersController>(force: true);
      }
      if (Get.isRegistered<HelpSupportController>()) {
        Get.delete<HelpSupportController>(force: true);
      }
      if (Get.isRegistered<SplashController>()) {
        Get.delete<SplashController>(force: true);
      }
      if (Get.isRegistered<CaregiverDashboardController>()) {
        Get.delete<CaregiverDashboardController>(force: true);
      }
      if (Get.isRegistered<ReceiverDashboardController>()) {
        Get.find<ReceiverDashboardController>().prepareForLogout();
        Get.delete<ReceiverDashboardController>(force: true);
      }
      if (Get.isRegistered<ProfileController>()) {
        Get.delete<ProfileController>(force: true);
      }

      // 5. Clear both current user AND all linked receiver caches.
      if (currentUid != null && currentUid.isNotEmpty) {
        await CacheService.instance.clearUserCache(currentUid);
      }
      for (final rid in receiverIdsToClear) {
        await CacheService.instance.clearUserCache(rid);
      }
      if (!skipPlatformCalls) {
        await AppImageCacheManager.emptyCache();
      }

      // 6. Clear current user state & recovery flag.
      isPasswordRecovery.value = false;
      user.value = null;
    } finally {
      _isCleaningUpLogout = false;
    }
  }

  Future<void> logOut() async {
    if (_isLoggingOut) return;
    _isLoggingOut = true;
    try {
      isLoading.value = true;
      final currentUid = user.value?.id ?? supabase.auth.currentUser?.id;

      await performLogoutCleanup(userId: currentUid);
      try {
        await supabase.auth
            .signOut(scope: SignOutScope.local)
            .timeout(const Duration(seconds: 10));
      } catch (e) {
        debugPrint("signOut warning: $e");
      }
      Get.offAll(() => LoginScreen());
    } catch (e) {
      AppSnackbar.show(
        'Logout Failed',
        'Could not sign out cleanly. Please try again.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
    } finally {
      isLoading.value = false;
      _isLoggingOut = false;
    }
  }

  /// Returns true when the user's last sign-in is older than [maxAge] and a
  /// recent re-authentication should be required before destructive actions.
  static bool requiresRecentReauth(
    DateTime? lastSignInAt,
    DateTime now, {
    Duration maxAge = const Duration(minutes: 15),
  }) {
    if (lastSignInAt == null) return true;
    return now.difference(lastSignInAt) > maxAge;
  }

  /// Permanently deletes the signed-in user's account via the `delete-account`
  /// Supabase Edge Function (EL-024 App Store / Play Store compliance).
  ///
  /// Callers should confirm intent (e.g. typed `"DELETE"` dialog in
  /// `ProfileController.onDeleteAccountTap`). Never calls post-delete
  /// authenticated writes (`flushPendingDoseEvents` / `fcm_token = null`).
  Future<bool> deleteAccount({bool confirmed = true}) async {
    if (!confirmed || _isLoggingOut) return false;
    final authUser = supabase.auth.currentUser;
    if (authUser == null) return false;

    final lastSignIn = authUser.lastSignInAt != null
        ? DateTime.tryParse(authUser.lastSignInAt!)?.toUtc()
        : null;
    if (requiresRecentReauth(lastSignIn, DateTime.now().toUtc())) {
      AppSnackbar.show(
        'Please Sign In Again',
        'For your security, sign out and sign back in before deleting your account.',
        backgroundColor: Colors.orange.shade800,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 6),
      );
      return false;
    }

    _isLoggingOut = true;
    isLoading.value = true;
    try {
      final currentUid = authUser.id;
      final response = await supabase.functions
          .invoke('delete-account')
          .timeout(const Duration(seconds: 20));

      if (response.status < 200 || response.status >= 300) {
        AppSnackbar.show(
          'Delete Failed',
          'Could not delete your account. Please try again.',
          backgroundColor: Colors.red,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
        );
        return false;
      }

      // Stop siren & wipe local state/native alarms WITHOUT issuing dead
      // authenticated writes against the already-deleted user row.
      await performLogoutCleanup(
        userId: currentUid,
        isAccountDeleted: true,
      );
      try {
        await supabase.auth.signOut().timeout(const Duration(seconds: 8));
      } catch (_) {}

      Get.offAll(() => LoginScreen());
      AppSnackbar.show(
        'Account Deleted',
        'Your account and associated data have been removed.',
        snackPosition: SnackPosition.BOTTOM,
      );
      return true;
    } catch (e) {
      debugPrint("deleteAccount error: $e");
      AppSnackbar.show(
        'Delete Failed',
        'Could not delete your account. Please check your connection.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
      );
      return false;
    } finally {
      isLoading.value = false;
      _isLoggingOut = false;
    }
  }

  // 🔄 RESET PASSWORD (EMAIL)
  Future<void> resetPassword(String email) async {
    final trimmed = email.trim();
    if (!isValidEmail(trimmed)) {
      AppSnackbar.show(
        "Error",
        "Please enter a valid email address.",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }
    if (isLoading.value) return;

    try {
      isLoading.value = true;

      await supabase.auth
          .resetPasswordForEmail(
            trimmed,
            redirectTo: "io.supabase.flutter://reset-callback/",
          )
          .timeout(const Duration(seconds: 20));

      AppSnackbar.show(
        "Success",
        "If an account exists for that email, a reset link has been sent.",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.green,
        colorText: Colors.white,
      );
    } catch (e) {
      AppSnackbar.show(
        "Error",
        _friendlyAuthError(e),
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      isLoading.value = false;
    }
  }

  /// Setting new password
  Future<void> setNewPassword(String newPassword) async {
    final validationError = validatePassword(newPassword);
    if (validationError != null) {
      AppSnackbar.show(
        'Error',
        validationError,
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }
    if (isLoading.value) return;

    try {
      isLoading.value = true;

      final response = await supabase.auth
          .updateUser(UserAttributes(password: newPassword.trim()))
          .timeout(const Duration(seconds: 20));

      if (response.user == null) {
        throw "Session expired. Please request a new reset link.";
      }

      isPasswordRecovery.value = false;

      AppSnackbar.show(
        "Success",
        "Password updated successfully.",
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.green,
        colorText: Colors.white,
      );

      _isLoggingOut = true;
      try {
        await performLogoutCleanup(userId: response.user!.id);
        await supabase.auth.signOut(scope: SignOutScope.global);
      } finally {
        _isLoggingOut = false;
      }
      Get.offAll(() => LoginScreen());
    } catch (e) {
      AppSnackbar.show(
        "Error",
        _friendlyAuthError(e),
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      isLoading.value = false;
    }
  }

  /// Updates user role (caregiver / receiver) and redirects them
  Future<void> updateUserRoleAndNavigate(String role) async {
    if (_isUpdatingRole || isLoading.value) return;
    if (role != 'caregiver' && role != 'receiver') {
      AppSnackbar.show(
        'Error',
        'Please select a valid role.',
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      return;
    }

    _isUpdatingRole = true;
    isLoading.value = true;

    try {
      final userId = supabase.auth.currentUser?.id;

      if (userId == null) {
        throw "User not found. Please log in again.";
      }

      await supabase
          .rpc('assign_user_role', params: {'p_role': role})
          .timeout(const Duration(seconds: 15));
      await userRepo.clearUser(userId);

      await fetchRoleAndNavigate(userId, forceRemote: true);
    } catch (e) {
      AppSnackbar.show(
        'Error',
        _friendlyAuthError(e),
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
    } finally {
      _isUpdatingRole = false;
      isLoading.value = false;
    }
  }

  // 🎯 FETCH USER ROLE + REDIRECT

  Future<void> fetchRoleAndNavigate(
    String userId, {
    bool forceRemote = false,
    bool claimDevice = false,
  }) async {
    if (isPasswordRecovery.value) return;

    try {
      final loadedUser = await userRepo.getUser(
        userId,
        forceRemote: forceRemote || claimDevice,
      );

      if (loadedUser == null) {
        throw "Could not retrieve user data.";
      }

      final localDeviceId = await DeviceIdentityService.getOrCreateDeviceId();
      if (claimDevice) {
        final claimed = await claimActiveDeviceForLogin(userId);
        if (claimed) {
          loadedUser.activeDeviceId = localDeviceId;
          await userRepo.cacheUser(loadedUser);
        }
        unawaited(NotificationService.syncFcmToken(force: true));
      } else if (isSupersededByAnotherDevice(
        remoteActiveDeviceId: loadedUser.activeDeviceId,
        localDeviceId: localDeviceId,
      )) {
        await _handleSupersededDevice(userId);
        return;
      } else if (loadedUser.activeDeviceId == null ||
          loadedUser.activeDeviceId!.trim().isEmpty) {
        // Legacy account upgrade: bind current session without kicking others.
        final claimed = await claimActiveDeviceForLogin(
          userId,
          revokeOtherSessions: false,
        );
        if (claimed) {
          loadedUser.activeDeviceId = localDeviceId;
          await userRepo.cacheUser(loadedUser);
        }
      }

      // Capture previous UID BEFORE overwriting user.value so account-switch
      // cleanup actually executes (fixes dead `prevUid != userId` bug!).
      final prevUid = user.value?.id;
      user.value = loadedUser;

      if (prevUid != null && prevUid.isNotEmpty && prevUid != userId) {
        await EmergencyAlertService.stop();
        await NativeGeofenceService.clearOnLogout();
        await NativeAlarmService.clearAllAlarms();
        LocationRealtimeManager.instance.clearAll();
        await CacheService.instance.clearUserCache(prevUid);
      }

      if (Get.isRegistered<CaregiverDashboardController>()) {
        Get.delete<CaregiverDashboardController>(force: true);
      }
      if (Get.isRegistered<ReceiverDashboardController>()) {
        Get.find<ReceiverDashboardController>().prepareForLogout();
        Get.delete<ReceiverDashboardController>(force: true);
      }
      if (Get.isRegistered<ReceiverLocationController>()) {
        Get.delete<ReceiverLocationController>(force: true);
      }
      if (Get.isRegistered<ActivityController>()) {
        Get.find<ActivityController>().resetState();
        Get.delete<ActivityController>(force: true);
      }
      if (Get.isRegistered<ProfileController>()) {
        Get.delete<ProfileController>(force: true);
      }

      if (Get.isRegistered<NavController>()) {
        Get.find<NavController>().selectedIndex.value = 0;
      }

      final role = user.value?.role?.trim();

      if (role == null || role.isEmpty || (role != "caregiver" && role != "receiver")) {
        Get.offAll(() => RoleSelectionView());
        return;
      }

      final linkKey = CacheService.userKey(userId, 'has_link');

      if (role == "caregiver") {
        bool isLinked = false;
        try {
          isLinked = await CareLinkRepository(supabase: supabase)
              .hasAnyLink(userId: userId, role: 'caregiver');
          await CacheService.instance.set(linkKey, isLinked);
        } catch (_) {
          final cachedState = CacheService.instance.get<bool>(linkKey);
          isLinked = cachedState?.data ?? false;
        }

        if (!isLinked) {
          Get.offAll(() => CareLinkScreen());
        } else {
          Get.offAll(() => const MainScaffold());
        }
      } else if (role == "receiver") {
        String? careId = user.value?.careId;
        if (careId == null || careId.isEmpty) {
          final careLinkController = Get.isRegistered<CareLinkController>()
              ? Get.find<CareLinkController>()
              : Get.put(CareLinkController(), permanent: true);
          careId = await careLinkController.generateAndAssignCareId(userId);
          user.value?.careId = careId;
          user.refresh();
        }

        bool isLinked = false;
        try {
          isLinked = await CareLinkRepository(supabase: supabase)
              .hasAnyLink(userId: userId, role: 'receiver');
          await CacheService.instance.set(linkKey, isLinked);
        } catch (_) {
          final cachedState = CacheService.instance.get<bool>(linkKey);
          isLinked = cachedState?.data ?? false;
        }

        if (!isLinked) {
          Get.offAll(() => CareIdDisplayScreen(careId: careId ?? ""));
        } else {
          Get.offAll(() => const MainScaffold());
        }
      }
    } catch (e) {
      debugPrint("fetchRoleAndNavigate error: $e");
      AppSnackbar.show(
        'Error',
        'Could not load user data.',
        backgroundColor: Colors.red,
        colorText: Colors.white,
      );
      Get.offAll(() => LoginScreen());
    }
  }

  Future<bool> updateUserData(Map<String, dynamic> data) async {
    final userId = user.value?.id;
    if (userId == null) return false;

    try {
      return await userRepo.updateUser(userId, data);
    } catch (e) {
      debugPrint("updateUserData error: $e");
      return false;
    }
  }
}
