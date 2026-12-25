import 'dart:async';
import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import '../../modules/chat/controllers/chat_controller.dart';
import '../../modules/dashboard/controllers/nav_controller.dart';
import '../repositories/event_repository.dart';
import '../repositories/task_repository.dart';
import 'alarm_sync_service.dart';
import 'app_logger.dart';
import 'cache_service.dart';
import 'device_identity_service.dart';
import 'native_alarm_service.dart';

class NotificationService {
  static final FirebaseMessaging _fcm = FirebaseMessaging.instance;
  static final FlutterLocalNotificationsPlugin _localNotifications = FlutterLocalNotificationsPlugin();
  static final _supabase = Supabase.instance.client;
  static StreamSubscription<String>? _tokenRefreshSub;
  static StreamSubscription<RemoteMessage>? _onMessageSub;
  static StreamSubscription<RemoteMessage>? _onMessageOpenedAppSub;
  static bool _isInitialized = false;
  static bool _isSyncingToken = false;
  static String? _sessionSyncedUserId;
  static String? _sessionSyncedToken;
  static Map<String, dynamic>? _pendingTapPayload;
  static String? _lastScheduleSyncKey;
  static DateTime? _lastScheduleSyncAt;
  static final RxInt doseSummaryRefreshTick = 0.obs;
  static const String alarmChannelId = 'alarm_channel_v2';
  static const String alarmSilentChannelId = 'alarm_silent_channel_v2';
  static const String missedAlarmChannelId = 'missed_alarm_channel_v2';
  static const Duration _syncDedupWindow = Duration(seconds: 10);

  /// Deduplicates burst `sync_schedules` pushes for the same task/timestamp.
  @visibleForTesting
  static bool shouldSkipSyncSchedules(
    Map<String, dynamic> data, {
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final taskId = (data['task_id'] ?? '').toString().trim();
    final minVersion = (data['min_version'] ?? '').toString().trim();
    final updatedAtMs = (data['updated_at_ms'] ?? '').toString().trim();
    final key = '$taskId:${minVersion.isNotEmpty ? minVersion : updatedAtMs}';
    if (_lastScheduleSyncKey == key &&
        _lastScheduleSyncAt != null &&
        current.difference(_lastScheduleSyncAt!) <= _syncDedupWindow) {
      return true;
    }
    _lastScheduleSyncKey = key;
    _lastScheduleSyncAt = current;
    return false;
  }

  @visibleForTesting
  static void resetSyncDedupState() {
    _lastScheduleSyncKey = null;
    _lastScheduleSyncAt = null;
  }

  /// Consumes and routes any notification tap deferred during cold start.
  static void consumePendingNotificationTap() {
    final pending = _pendingTapPayload;
    if (pending == null) return;
    _pendingTapPayload = null;
    handleNotificationClick(pending);
  }

  /// Resolves the destination tab index for a notification payload [data].
  static int? resolveTabForNotification(Map<String, dynamic> data) {
    final type = data['type']?.toString() ?? '';
    switch (type) {
      case 'chat':
        return 1;
      case 'location_alert':
      case 'sos':
        return 2;
      case 'task_added':
      case 'task_deleted':
      case 'task_completed':
      case 'event_added':
      case 'event_deleted':
      case 'event_update':
      case 'mood_update':
      case 'app_opened':
      case 'alarm_trigger':
      case 'alarm_missed':
      case 'alarm_snoozed':
      case 'alarm_dismissed':
        return 0;
      default:
        return null;
    }
  }

  /// Returns true when notification permission is already granted (or provisional).
  static Future<bool> hasPermission() async {
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _localNotifications
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();
        if (androidPlugin != null) {
          final enabled = await androidPlugin.areNotificationsEnabled();
          if (enabled == false) return false;
          if (enabled == true) return true;
        }
      }
      final settings = await _fcm.getNotificationSettings();
      return settings.authorizationStatus == AuthorizationStatus.authorized ||
          settings.authorizationStatus == AuthorizationStatus.provisional;
    } catch (_) {
      return false;
    }
  }

  /// Requests OS notification permission and returns whether it was granted.
  static Future<bool> requestPermissionIfNeeded() async {
    try {
      bool granted = false;
      final settings = await _fcm.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );
      granted =
          settings.authorizationStatus == AuthorizationStatus.authorized ||
              settings.authorizationStatus == AuthorizationStatus.provisional;

      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final androidPlugin = _localNotifications
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>();
        if (androidPlugin != null) {
          final androidGranted =
              await androidPlugin.requestNotificationsPermission();
          if (androidGranted != null) {
            granted = androidGranted;
          }
        }
      }

      if (granted) {
        debugPrint("🔔 Notification permission granted");
        unawaited(syncFcmToken(force: true));
      } else {
        debugPrint("❌ Notification permission denied");
      }
      return granted;
    } catch (e) {
      debugPrint("⚠️ Notification permission request error: $e");
      return false;
    }
  }

  /// Delegates Android notification channel creation exclusively to native
  /// Kotlin (`MyFirebaseMessagingService.ensureNotificationChannels`) so Dart
  /// never creates channels first with incomplete OS properties (bypassDnd,
  /// lockscreen visibility, or USAGE_ALARM sound).
  @visibleForTesting
  static Future<bool> ensureAndroidChannels({
    Future<bool> Function()? nativeEnsurer,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    final ensure = nativeEnsurer ?? NativeAlarmService.ensureNotificationChannels;
    try {
      return await ensure();
    } catch (e) {
      debugPrint('⚠️ Failed ensuring native Android notification channels: $e');
      return false;
    }
  }

  static Future<void> _createAndroidChannels() async {
    await ensureAndroidChannels();
  }

  static Future<void> init({bool requestPermissionOnInit = true}) async {
    // 1. Initialize Local Notifications for Foreground display
    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    const InitializationSettings initializationSettings = InitializationSettings(
      android: initializationSettingsAndroid,
      iOS: DarwinInitializationSettings(),
    );

    await _localNotifications.initialize(
      initializationSettings,
      onDidReceiveNotificationResponse: _onNotificationTapped,
    );

    // 2. Ensure Android notification channels exist before any push arrives.
    await _createAndroidChannels();

    // 3. Request Permission (deferred when requestPermissionOnInit is false so
    // users see a plain-language rationale after sign-in).
    if (requestPermissionOnInit) {
      await requestPermissionIfNeeded();
    }

    // 4. Native MyFirebaseMessagingService.kt handles all background/terminated
    // FCM payloads without spinning up a redundant second FlutterEngine on launch.

    // 5. Attach foreground & tap listeners (safe against duplicates).
    _ensureMessageListeners();

    // Check if app was opened from a terminated state via notification;
    // defer routing until MainScaffold / NavController is mounted.
    if (!_isInitialized) {
      _isInitialized = true;
      RemoteMessage? initialMessage = await _fcm.getInitialMessage();
      if (initialMessage != null) {
        debugPrint("🖱️ Notification tapped (Terminated): ${initialMessage.data}");
        _pendingTapPayload = Map<String, dynamic>.from(initialMessage.data);
      }
    }

    // 6. Sync Token in the background so cold-start network delays never block runApp().
    unawaited(syncFcmToken());
    _ensureTokenRefreshListener();
  }

  static void _ensureMessageListeners() {
    _onMessageSub ??= FirebaseMessaging.onMessage.listen((RemoteMessage message) {
      debugPrint("📩 Foreground message received: ${message.notification?.title ?? message.data['title']}");
      _showLocalNotification(message);
    });
    _onMessageOpenedAppSub ??=
        FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
      debugPrint("🖱️ Notification tapped (Background): ${message.data}");
      handleNotificationClick(message.data);
    });
  }

  static void _ensureTokenRefreshListener() {
    if (_tokenRefreshSub != null) return;
    _tokenRefreshSub = _fcm.onTokenRefresh.listen((newToken) {
      unawaited(_saveTokenToDatabase(newToken, force: true));
    });
  }

  /// Re-attaches listeners and retries FCM token sync on app resume if the
  /// token has not yet been confirmed for the current session.
  static Future<void> onAppResumed() async {
    if (kIsWeb || !_isInitialized) return;
    _ensureMessageListeners();
    _ensureTokenRefreshListener();
    final uid = _safeCurrentUserId();
    if (uid == null || uid.isEmpty) return;
    if (_sessionSyncedUserId != uid || _sessionSyncedToken == null) {
      await syncFcmToken();
    }
  }

  /// Cancels the centralized FCM listeners (called on logout).
  static Future<void> cancelTokenRefreshListener() async {
    await _tokenRefreshSub?.cancel();
    _tokenRefreshSub = null;
    await _onMessageSub?.cancel();
    _onMessageSub = null;
    await _onMessageOpenedAppSub?.cancel();
    _onMessageOpenedAppSub = null;
    _sessionSyncedUserId = null;
    _sessionSyncedToken = null;
    _pendingTapPayload = null;
    _isSyncingToken = false;
    _lastScheduleSyncKey = null;
    _lastScheduleSyncAt = null;
    doseSummaryRefreshTick.value = 0;
  }

  /// Returns true when a PostgREST error indicates the single-device migration
  /// RPC or column is not yet deployed on the backend.
  static bool isMissingSingleDeviceSchema(PostgrestException e) {
    final code = e.code ?? '';
    return code == 'PGRST202' ||
        code == '42883' ||
        code == 'PGRST204' ||
        code == '42703';
  }

  /// Clears the server-side FCM token via the guarded `release_active_device_and_token`
  /// RPC (with safe conditional legacy fallback when the RPC is absent) so a
  /// logged-out or superseded device can never wipe another active device's token.
  @visibleForTesting
  static Future<bool> clearServerTokenWithAdapters({
    required String userId,
    required String deviceId,
    required String? cachedToken,
    required Future<dynamic> Function(String deviceId) releaseRpc,
    required Future<void> Function(String userId, String expectedToken)
        legacyConditionalClear,
  }) async {
    try {
      await releaseRpc(deviceId);
      return true;
    } on PostgrestException catch (e) {
      if (!isMissingSingleDeviceSchema(e)) {
        rethrow;
      }
      if (cachedToken != null && cachedToken.isNotEmpty) {
        await legacyConditionalClear(userId, cachedToken);
        return true;
      }
      // Do NOT unconditionally null users.fcm_token when cachedToken is unknown.
      return false;
    }
  }

  /// Clears the server-side FCM token for [userId] (only when this device still
  /// owns the active slot) and deletes the local FCM registration token so
  /// logged-out phones stop receiving pushes (F-002).
  static Future<void> clearTokenOnLogout(String? userId) async {
    await cancelTokenRefreshListener();
    final effectiveUid =
        (userId != null && userId.isNotEmpty) ? userId : _supabase.auth.currentUser?.id;
    if (effectiveUid != null && effectiveUid.isNotEmpty) {
      String? cachedToken;
      try {
        cachedToken = CacheService.instance
            .get<String>(CacheService.userKey(effectiveUid, 'fcm_token'))
            ?.data;
      } catch (_) {}
      try {
        final deviceId = await DeviceIdentityService.getOrCreateDeviceId(
          mirrorToNative: false,
        );
        final cleared = await clearServerTokenWithAdapters(
          userId: effectiveUid,
          deviceId: deviceId,
          cachedToken: cachedToken,
          releaseRpc: (id) => _supabase
              .rpc('release_active_device_and_token', params: {'p_device_id': id})
              .timeout(const Duration(seconds: 8)),
          legacyConditionalClear: (uid, expectedToken) async {
            final updated = await _supabase
                .from('users')
                .update({
                  'fcm_token': null,
                  'updated_at': DateTime.now().toUtc().toIso8601String(),
                })
                .eq('id', uid)
                .eq('fcm_token', expectedToken)
                .select('id')
                .timeout(const Duration(seconds: 8));
            if ((updated as List).isEmpty) {
              AppLogger.warn(
                'NotificationService',
                'clearTokenOnLogout legacy clear updated 0 rows for uid=$uid (check RLS policy)',
              );
            }
          },
        );
        if (!cleared) {
          AppLogger.warn(
            'NotificationService',
            'clearTokenOnLogout skipped server clear for uid=$effectiveUid (missing RPC & cached token)',
          );
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('⚠️ Failed clearing server fcm_token on logout: $e');
        }
      }
      try {
        await CacheService.instance.remove(
          CacheService.userKey(effectiveUid, 'fcm_token'),
        );
      } catch (_) {}
    }
    if (!kIsWeb) {
      try {
        await _fcm.deleteToken();
      } catch (e) {
        if (kDebugMode) {
          debugPrint('⚠️ Failed deleting local FCM token on logout: $e');
        }
      }
    }
  }

  /// Handles foreground FCM data side-effects (schedule sync & mood refresh)
  /// before any blank-notification check. Returns `true` when the message is a
  /// silent command and no local notification banner should be displayed.
  @visibleForTesting
  static Future<bool> handleForegroundDataEvent(
    Map<String, dynamic> data, {
    String? userId,
    TaskRepository? taskRepo,
    EventRepository? eventRepo,
    bool syncNativeAlarms = true,
  }) async {
    final String? type = data['type']?.toString();

    if (type == 'sync_schedules') {
      if (shouldSkipSyncSchedules(data)) {
        debugPrint("ℹ️ Skipping duplicate foreground sync_schedules push");
        return true;
      }
      final uid = userId ?? _safeCurrentUserId();
      if (uid != null && uid.isNotEmpty) {
        final targetReceiverId = data['receiver_id']?.toString();
        if (targetReceiverId == null ||
            targetReceiverId.isEmpty ||
            targetReceiverId == uid) {
          unawaited(
            AlarmSyncService.syncAllAlarmsToDevice(
              userId: uid,
              supabase: (taskRepo == null || eventRepo == null) ? _supabase : null,
              taskRepo: taskRepo,
              eventRepo: eventRepo,
              syncNativeAlarms: syncNativeAlarms,
            ),
          );
        }
      }
      return true;
    }

    if (type == 'mood_update') {
      if (Get.isRegistered<CaregiverDashboardController>()) {
        final cg = Get.find<CaregiverDashboardController>();
        if (!cg.isClosed) {
          debugPrint("🙂 Foreground mood_update FCM → refreshing fetchReceiverMood()");
          unawaited(cg.fetchReceiverMood());
        }
      }
    }

    return false;
  }

  static String? _safeCurrentUserId() {
    try {
      return _supabase.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _showLocalNotification(RemoteMessage message) async {
    if (kIsWeb) return;

    final String? type = message.data['type'];

    // Handle foreground data refreshes before any early return / blank check.
    final isSilentCommand = await handleForegroundDataEvent(message.data);
    if (isSilentCommand) return;

    // Trigger live refresh of caregiver Today's Dose Summary when relevant pushes arrive.
    if (type == 'task_completed' ||
        type == 'alarm_snoozed' ||
        type == 'alarm_missed' ||
        type == 'alarm_dismissed' ||
        type == 'task_added' ||
        type == 'task_deleted') {
      doseSummaryRefreshTick.value++;
    }

    // Don't show duplicate in-app banner for silent remote commands.
    if (type == 'schedule_alarm' ||
        type == 'cancel_alarm' ||
        type == 'sync_geofence' ||
        type == 'remove_geofence') {
      return;
    }

    // On Android, AlarmService (via MyFirebaseMessagingService) already shows
    // the full-screen urgent alarm notification for `sos` and `alarm_trigger`.
    if (defaultTargetPlatform == TargetPlatform.android &&
        (type == 'sos' || type == 'alarm_trigger')) {
      return;
    }

    // Don't show in-app banner for chat if user is already actively looking at that chat
    if (type == 'chat') {
      final String? chatId = message.data['chat_id']?.toString();
      if (ChatController.shouldSuppressNotification(chatId)) {
        debugPrint("🔇 Chat screen is currently open for $chatId. Skipping banner.");
        return;
      }
    }

    // Resolve title and body from notification payload OR data payload
    String? title = message.notification?.title;
    if (title == null || title.trim().isEmpty) {
      title = message.data['title'] ?? message.data['sender_name'];
    }

    String? body = message.notification?.body;
    if (body == null || body.trim().isEmpty) {
      body = message.data['body'] ?? message.data['message'];
    }

    title = title?.trim();
    body = body?.trim();

    // NEVER show blank notifications
    final bool isTitleEmpty = title == null || title.isEmpty;
    final bool isBodyEmpty = body == null || body.isEmpty;

    if (isTitleEmpty && isBodyEmpty) {
      debugPrint("⚠️ Skipping blank notification (both title and body are empty)");
      return;
    }

    final String safeTitle = isTitleEmpty ? (type == 'chat' ? 'New Message' : 'ElderCare') : title;
    final String safeBody = isBodyEmpty ? 'You have a new notification' : body;

    // Pick channel matching native side
    String channelId = 'default_channel';
    String channelName = 'General Notifications';

    if (type == 'sos' || type == 'alarm_trigger' || type == 'alarm_missed') {
      channelId = alarmChannelId;
      channelName = 'Alarms';
    } else if (type == 'chat') {
      channelId = 'chat_channel';
      channelName = 'Chat Messages';
    } else if (type == 'mood_update' ||
        type == 'location_alert' ||
        type == 'event_update' ||
        type == 'alarm_snoozed' ||
        type == 'alarm_dismissed' ||
        type == 'task_completed') {
      channelId = 'update_channel';
      channelName = 'Receiver Updates';
    }

    // Deterministic positive 31-bit notification ID to prevent collisions.
    final int notificationId = _stableNotificationId(
      message.messageId ?? '${type ?? "general"}:${message.data["alarm_id"] ?? ""}:$safeTitle:$safeBody',
    );

    await _localNotifications.show(
      notificationId,
      safeTitle,
      safeBody,
      NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          channelName,
          importance: Importance.max,
          priority: Priority.high,
          showWhen: true,
        ),
      ),
      payload: jsonEncode(message.data),
    );
  }

  static int _stableNotificationId(String key) {
    final hash = key.hashCode & 0x7FFFFFFF;
    return hash == 0 ? 1 : hash;
  }

  static void _onNotificationTapped(NotificationResponse response) {
    debugPrint("🖱️ Local notification tapped: ${response.payload}");
    final raw = response.payload;
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        handleNotificationClick(Map<String, dynamic>.from(decoded));
      }
    } catch (e) {
      debugPrint("⚠️ Failed parsing notification payload: $e");
    }
  }

  static void handleNotificationClick(Map<String, dynamic> data) {
    if (!Get.isRegistered<NavController>()) {
      _pendingTapPayload = Map<String, dynamic>.from(data);
      return;
    }
    final targetTab = resolveTabForNotification(data);
    if (targetTab != null) {
      Get.find<NavController>().changeTab(targetTab);
    }
  }

  static Future<void> syncFcmToken({bool force = false}) async {
    if (kIsWeb || _isSyncingToken) return;
    final userId = _supabase.auth.currentUser?.id;
    if (userId == null) return;

    _isSyncingToken = true;
    try {
      // Always re-attach listeners in case user logged out and back in
      // without restarting the app process.
      _ensureMessageListeners();
      _ensureTokenRefreshListener();
      final token = await _fcm.getToken().timeout(const Duration(seconds: 10));
      if (token != null && token.isNotEmpty) {
        await _saveTokenToDatabase(token, force: force);
      }
    } catch (e) {
      debugPrint("❌ Error syncing FCM token: $e");
    } finally {
      _isSyncingToken = false;
    }
  }

  /// Pure helper for checking whether an FCM token write is required.
  static bool shouldUpdateFcmToken({
    required String? incomingToken,
    required String? cachedToken,
  }) {
    if (incomingToken == null || incomingToken.isEmpty) return false;
    return incomingToken != cachedToken;
  }

  /// Pure helper deciding whether to persist [incomingToken] to the DB.
  /// Writes once per app session (healing cleared/missing server tokens) and
  /// whenever the token changes or [force] is true.
  static bool shouldPersistTokenForSession({
    required String userId,
    required String? incomingToken,
    required String? cachedToken,
    required String? sessionSyncedUserId,
    required String? sessionSyncedToken,
    bool force = false,
  }) {
    if (incomingToken == null || incomingToken.isEmpty) return false;
    if (force) return true;
    if (shouldUpdateFcmToken(
      incomingToken: incomingToken,
      cachedToken: cachedToken,
    )) {
      return true;
    }
    return sessionSyncedUserId != userId || sessionSyncedToken != incomingToken;
  }

  static Future<void> _saveTokenToDatabase(String token, {bool force = false}) async {
    final userId = _supabase.auth.currentUser?.id;
    if (userId == null || token.isEmpty) return;

    final cacheKey = CacheService.userKey(userId, 'fcm_token');
    String? cachedToken;
    try {
      cachedToken = CacheService.instance.get<String>(cacheKey)?.data;
    } catch (_) {}

    if (!shouldPersistTokenForSession(
      userId: userId,
      incomingToken: token,
      cachedToken: cachedToken,
      sessionSyncedUserId: _sessionSyncedUserId,
      sessionSyncedToken: _sessionSyncedToken,
      force: force,
    )) {
      debugPrint("ℹ️ FCM token already synced for $userId; skipping DB write");
      return;
    }

    try {
      final deviceId = await DeviceIdentityService.getOrCreateDeviceId();
      final payload = {
        'fcm_token': token,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };
      bool updated = false;
      try {
        final rows = await _supabase
            .from('users')
            .update(payload)
            .eq('id', userId)
            .eq('active_device_id', deviceId)
            .select('id')
            .timeout(const Duration(seconds: 10));
        updated = (rows as List).isNotEmpty;
      } on PostgrestException catch (e) {
        if (!isMissingSingleDeviceSchema(e)) rethrow;
        // Pre-migration fallback when active_device_id column is not yet live.
        final rows = await _supabase
            .from('users')
            .update(payload)
            .eq('id', userId)
            .select('id')
            .timeout(const Duration(seconds: 10));
        updated = (rows as List).isNotEmpty;
        if (!updated) {
          AppLogger.warn(
            'NotificationService',
            '_saveTokenToDatabase fallback updated 0 rows for uid=$userId (check RLS policy)',
          );
        }
      }

      if (!updated) {
        debugPrint("ℹ️ Skipped FCM token write: device is not active for $userId");
        return;
      }
      _sessionSyncedUserId = userId;
      _sessionSyncedToken = token;
      try {
        await CacheService.instance.set(cacheKey, token);
      } catch (_) {}
      debugPrint("✅ FCM token synced for user: $userId");
    } catch (e) {
      debugPrint("❌ Failed to save FCM token to DB: $e");
    }
  }
}
