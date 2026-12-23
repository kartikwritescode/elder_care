import 'dart:async';
import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../modules/chat/controllers/chat_controller.dart';
import '../../modules/dashboard/controllers/nav_controller.dart';
import 'alarm_sync_service.dart';
import 'cache_service.dart';

/// Top-level background message handler for FCM.
/// Must be outside any class.
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  debugPrint("📩 Background message received: ${message.messageId}");
  // Note: Native side (MyFirebaseMessagingService.kt) also handles this.
}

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

  /// Creates all Android notification channels eagerly on startup so background
  /// FCM notifications referencing a channel_id always have a valid high-importance
  /// channel before the first push arrives.
  static Future<void> _createAndroidChannels() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final androidPlugin = _localNotifications
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin == null) return;

    const channels = <AndroidNotificationChannel>[
      AndroidNotificationChannel(
        'alarm_channel',
        'Alarms',
        description: 'Urgent medication alarms and SOS alerts',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ),
      AndroidNotificationChannel(
        'alarm_silent_channel',
        'Active Alarm Ringing',
        description: 'Ongoing notification while an alarm or SOS is ringing',
        importance: Importance.high,
        playSound: false,
        enableVibration: true,
      ),
      AndroidNotificationChannel(
        'missed_alarm_channel',
        'Missed Medication Alerts',
        description: 'Follow-up alerts for unanswered medication reminders',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
      ),
      AndroidNotificationChannel(
        'chat_channel',
        'Chat Messages',
        description: 'Messages between caregivers and care receivers',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
      ),
      AndroidNotificationChannel(
        'update_channel',
        'Receiver Updates',
        description: 'Location, mood, and medication status updates',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
      ),
      AndroidNotificationChannel(
        'default_channel',
        'General Notifications',
        description: 'General task and event notifications',
        importance: Importance.high,
        playSound: true,
        enableVibration: true,
      ),
    ];

    for (final channel in channels) {
      try {
        await androidPlugin.createNotificationChannel(channel);
      } catch (e) {
        debugPrint('⚠️ Failed creating channel ${channel.id}: $e');
      }
    }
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

    // 4. Register Background Handler
    FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);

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

    // 6. Sync Token with a single centralized refresh listener
    await syncFcmToken();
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
    if (kIsWeb) return;
    _ensureMessageListeners();
    _ensureTokenRefreshListener();
    final uid = _supabase.auth.currentUser?.id;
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
  }

  /// Clears the server-side FCM token for [userId] and rotates/deletes the
  /// local FCM registration token so logged-out phones stop receiving pushes (F-002).
  static Future<void> clearTokenOnLogout(String? userId) async {
    await cancelTokenRefreshListener();
    final effectiveUid =
        (userId != null && userId.isNotEmpty) ? userId : _supabase.auth.currentUser?.id;
    if (effectiveUid != null && effectiveUid.isNotEmpty) {
      try {
        await _supabase.from('users').update({
          'fcm_token': null,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }).eq('id', effectiveUid);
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

  static Future<void> _showLocalNotification(RemoteMessage message) async {
    if (kIsWeb) return;

    final String? type = message.data['type'];

    // Silent data-only schedule reconciliation hint in foreground.
    if (type == 'sync_schedules') {
      final uid = _supabase.auth.currentUser?.id;
      if (uid != null && uid.isNotEmpty) {
        unawaited(AlarmSyncService.syncAllAlarmsToDevice(userId: uid, supabase: _supabase));
      }
      return;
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
      final String? chatId = message.data['chat_id'];
      if (chatId != null && ChatController.currentlyVisibleChatId == chatId) {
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
      channelId = 'alarm_channel';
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
      final token = await _fcm.getToken();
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
      await _supabase.from('users').update({
        'fcm_token': token,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', userId);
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
