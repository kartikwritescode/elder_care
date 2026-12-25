import 'dart:async';

import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:health/health.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../app/utils/user_error_messages.dart';
import '../../../core/config/app_config.dart';
import '../../../core/models/task_model.dart';
import '../../../core/repositories/task_repository.dart';
import '../../../core/repositories/user_repository.dart';
import '../../../core/services/adaptive_location_policy.dart';
import '../../../core/services/alarm_sync_service.dart';
import '../../../core/services/app_logger.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/consent_service.dart';
import '../../../core/services/fcm_service.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../../core/services/native_geofence_service.dart';
import '../../../core/services/notification_service.dart';
import '../../../core/services/safe_zone_evaluator.dart';
import '../../events/controllers/events_controller.dart';
import '../../events/widgets/healthconnect_dialog.dart';
import '../../tasks/controllers/task_controller.dart';
import '../services/receiver_sos_coordinator.dart';
import '../services/receiver_steps_service.dart';
import 'activity_controller.dart';
import 'reciever_location_controller.dart';

class ReceiverDashboardController extends GetxController {
  final SupabaseClient supabase = Supabase.instance.client;
  TaskController get taskController => Get.find<TaskController>();

  // user info
  final userName = ''.obs;

  String get greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return "Good Morning";
    if (hour < 17) return "Good Afternoon";
    return "Good Evening";
  }

  // mood
  final selectedMood = ''.obs;
  final moodSubmittedToday = false.obs;
  
// MOOD CONFIG (ORDERED: HAPPY → SAD)

  final List<Map<String, String>> moodOptions = [
    {'key': 'very_happy', 'emoji': '😄'},
    {'key': 'happy', 'emoji': '😃'},
    {'key': 'neutral', 'emoji': '😐'},
    {'key': 'sad', 'emoji': '😔'},
    {'key': 'very_sad', 'emoji': '😣'},
  ];



  // DEVICE STATUS
  
  final Battery _battery = Battery();
  final batteryLevel = 0.obs;
  final isCharging = false.obs;
  final isDeviceConnected = false.obs;
  DateTime? lastDeviceSync;

  
  // LOCATION SHARING
  
  Timer? _locationTimer;
  bool _locationStarted = false;
  bool _isStartingLocation = false;
  bool _isSendingLocation = false;
  bool _promptedLocationSettings = false;
  bool _promptedFineLocationRationale = false;
  bool _promptedPreciseLocation = false;
  bool _hasExitedSafeZone = false;
  SafeZoneEvalState _safeZoneState = const SafeZoneEvalState(geofenceId: '');
  bool _safeZoneStateLoaded = false;
  bool _nativeGeofenceRegisteredWithBg = false;
  bool _promptedBackgroundPermission = false;
  bool _promptedNotificationPermission = false;
  bool _skipFlushOnClose = false;
  String? _cachedCaregiverId;
  List<String> _cachedCaregiverIds = const [];
  DateTime? _caregiverIdsCachedAt;
  static const Duration caregiverIdsTtl = Duration(minutes: 5);
  static const Duration appOpenedDebounce = Duration(hours: 6);
  static const Duration heavyResumeCooldown = Duration(seconds: 20);
  static const Duration _geofenceEventTtl = Duration(hours: 24);
  static const int _maxGeofenceEventRetries = 5;
  StreamSubscription<AuthState>? _authStateSub;
  final isSharingLocation = false.obs;
  final isSharingPaused = false.obs;
  final hasTrackingConsent = false.obs;
  bool _promptedTrackingConsent = false;
  final locationStatusMessage = "Initializing...".obs;
  final RxBool hasLocationIssue = false.obs;
  final RxString healthConnectStatusMessage = "".obs;
  final RxBool hasHealthConnectIssue = false.obs;
  final RxString healthConnectActionLabel = "Enable".obs;
  final RxString healthConnectSubtitle = "Optional · Tap to connect".obs;
  final RxBool locationPermissionDeniedForever = false.obs;
  final RxBool locationIsApproximateOnly = false.obs;

  bool _isAppInForeground = true;
  bool _isResuming = false;
  DateTime? _lastResumeAt;
  DateTime? _lastHeavyResumeAt;
  static const Duration resumeCooldown = Duration(seconds: 3);
  Future<void>? _geofenceSyncInFlight;
  TrackingMode _trackingMode = TrackingMode.moving;
  int _stationaryStreak = 0;
  final AdaptiveTrackingConfig trackingConfig = AdaptiveLocationPolicy.defaultConfig;
  RealtimeChannel? _trackingChannel;
  DateTime? _lastDbLocationSync;
  DateTime? _nextDbRetryAllowedAt;
  double? _lastDbLatitude;
  double? _lastDbLongitude;
  DateTime? _lastFixTimestamp;
  bool _isSyncingLocationToDb = false;
  bool _locationDirty = false;
  double? _lastLatitude;
  double? _lastLongitude;

  // GEOFENCE CACHE (30-min TTL)
  static const Duration _geofenceTtl = Duration(minutes: 30);
  Map<String, dynamic>? _cachedGeofence;
  DateTime? _geofenceCachedAt;

  bool get _isGeofenceMemoryValid {
    if (_cachedGeofence == null || _geofenceCachedAt == null) return false;
    return DateTime.now().difference(_geofenceCachedAt!) < _geofenceTtl;
  }

  
  // STEPS
  
  Timer? _stepsFlushTimer;
  static const Duration _stepSyncInterval = Duration(minutes: 20);
  int? _lastSyncedSteps;
  String? _lastSyncedStepDate;
  bool _isSyncingSteps = false;
  bool _stepsStarted = false;
  bool _isStartingSteps = false;
  bool _healthDialogShown = false;
  bool _isSendingSOS = false;
  final RxBool isSendingSOS = false.obs;
  bool _isRefreshing = false;
  bool _isReconcilingTakenAlarms = false;

  static const Duration _networkTimeout = Duration(seconds: 10);
  static const Duration _locationTimeout = Duration(seconds: 10);
  
  // UI STATE
  
  final isLoading = false.obs;

  Future<void> _runGuarded(
    String label,
    Future<void> Function() task, {
    Duration timeout = _networkTimeout,
  }) async {
    try {
      await task().timeout(timeout);
    } catch (e) {
      debugPrint("⚠️ [$label] failed or timed out: $e");
    }
  }

  
  // INIT
  
  @override
  void onInit() {
    super.onInit();
    debugPrint("🚀 ReceiverDashboardController initialized");
    _setupNativeGeofenceListeners();
    loadDashboard();

    syncFcmToken();
    _notifyCaregiverAppOpened();
    unawaited(reconcilePendingTakenAlarms());
  }

  void _setupNativeGeofenceListeners() {
    if (!NativeGeofenceService.isSupported) return;

    NativeGeofenceService.setTransitionListener((event) {
      final transition = event['transition']?.toString();
      final isOutside = event['isOutside'] == true;
      final previousOutside = _hasExitedSafeZone;
      _hasExitedSafeZone = isOutside;
      if (isOutside && !previousOutside) {
        _setTrackingMode(TrackingMode.breach);
      } else if (!isOutside && previousOutside) {
        _stationaryStreak = 0;
        _setTrackingMode(TrackingMode.moving);
      }
      debugPrint("📍 Native geofence event received in Flutter: $transition (outside=$isOutside)");
    });

    _authStateSub?.cancel();
    _authStateSub = supabase.auth.onAuthStateChange.listen((data) {
      final session = data.session;
      if (session == null) {
        _nativeGeofenceRegisteredWithBg = false;
        invalidateCaregiverIdsCache();
        return;
      }
      unawaited(_syncNativeAuthContext(caregiverId: _cachedCaregiverId));
    });
  }

  /// Returns true when the cached caregiver list is still within [ttl].
  static bool isCaregiverIdsCacheValid({
    required DateTime? cachedAt,
    required DateTime now,
    Duration ttl = caregiverIdsTtl,
  }) {
    if (cachedAt == null) return false;
    return now.difference(cachedAt) < ttl;
  }

  /// Invalidates the caregiver IDs TTL cache (called on link/unlink/resume/logout).
  void invalidateCaregiverIdsCache() {
    _caregiverIdsCachedAt = null;
    _cachedCaregiverIds = const [];
    _cachedCaregiverId = null;
  }

  /// Returns true when an `app_opened` push should be sent (debounced to 6h).
  static bool shouldNotifyAppOpened({
    required DateTime? lastSentAt,
    required DateTime now,
    Duration debounce = appOpenedDebounce,
  }) {
    if (lastSentAt == null) return true;
    return now.difference(lastSentAt) >= debounce;
  }

  /// Returns true when heavy resume syncs (alarms, readiness, geofence server sync)
  /// should run based on [cooldown].
  static bool shouldRunHeavyResume({
    required DateTime? lastHeavyResumeAt,
    required DateTime now,
    Duration cooldown = heavyResumeCooldown,
    bool force = false,
  }) {
    if (force || lastHeavyResumeAt == null) return true;
    return now.difference(lastHeavyResumeAt) >= cooldown;
  }

  /// Filters out caregivers who already received this geofence event alert.
  @visibleForTesting
  static List<String> remainingGeofenceRecipients({
    required List<String> caregiverIds,
    required Set<String> deliveredIds,
  }) {
    return caregiverIds.where((id) => !deliveredIds.contains(id)).toList();
  }

  /// Returns true when a resume sync should proceed (not already in flight
  /// and past [cooldown] since the previous resume started).
  @visibleForTesting
  static bool shouldRunResume({
    required bool isResuming,
    required DateTime? lastResumeAt,
    required DateTime now,
    Duration cooldown = resumeCooldown,
    bool force = false,
  }) {
    if (isResuming) return false;
    if (force || lastResumeAt == null) return true;
    return now.difference(lastResumeAt) >= cooldown;
  }

  Future<void> onAppResumed({bool force = false}) async {
    if (isClosed) return;
    _isAppInForeground = true;
    final now = DateTime.now();
    if (!shouldRunResume(
      isResuming: _isResuming,
      lastResumeAt: _lastResumeAt,
      now: now,
      force: force,
    )) {
      debugPrint("⏭️ Skipping duplicate onAppResumed()");
      return;
    }

    _isResuming = true;
    _lastResumeAt = now;
    try {
      // Invalidate caregiver link cache on resume so link/unlink changes apply promptly.
      _caregiverIdsCachedAt = null;
      await _syncNativeAuthContext();

      // Always flush urgent queues immediately on resume.
      await flushPendingOfflineSos();
      await _flushPendingGeofenceEvents();
      await reconcilePendingTakenAlarms();

      final uid = supabase.auth.currentUser?.id;
      final runHeavy = shouldRunHeavyResume(
        lastHeavyResumeAt: _lastHeavyResumeAt,
        now: now,
        force: force,
      );
      if (runHeavy) {
        _lastHeavyResumeAt = now;
        if (uid != null && uid.isNotEmpty) {
          unawaited(AlarmSyncService.checkAndReportAlarmReadiness(supabase: supabase, userId: uid));
          unawaited(AlarmSyncService.syncAllAlarmsToDevice(userId: uid, supabase: supabase));
        }
      }

      if (!isSharingPaused.value && hasTrackingConsent.value) {
        if (_locationStarted) {
          if (uid != null && uid.isNotEmpty) {
            _initTrackingChannel(uid);
          }
          if (runHeavy) {
            // Force fresh geofence fetch on resume so remote edits/deletes take effect immediately.
            _cachedGeofence = null;
            _geofenceCachedAt = null;
            await _syncNativeGeofenceFromCacheOrServer();
          }
          _scheduleNextLocationTick();
          unawaited(_sendLocationOnce());
        } else {
          // Retry automatically after user returns from GPS/permission settings;
          // startAutomaticLocationSharing() handles geofence sync itself.
          _cachedGeofence = null;
          _geofenceCachedAt = null;
          unawaited(startAutomaticLocationSharing(interactive: false));
        }
      }
      if (_stepsStarted) {
        _startStepSyncTimer();
        if (runHeavy) unawaited(_fetchTodaySteps());
      } else if (runHeavy) {
        unawaited(startStepTracking());
      }
    } finally {
      _isResuming = false;
    }
  }

  Future<void> onAppBackgrounded() async {
    if (!_isAppInForeground) return;
    _isAppInForeground = false;
    // Pause tracking broadcast channel while backgrounded to save Realtime connections;
    // native geofencing still owns background Safe Zone monitoring.
    _cleanupTrackingChannel();
    // Pause UI-isolate timer when native Android geofencing owns background monitoring.
    if (_nativeGeofenceRegisteredWithBg) {
      _locationTimer?.cancel();
      _locationTimer = null;
      debugPrint("⏸️ Paused adaptive GPS timer in background (native geofencing active)");
    }
    // Pause periodic Health Connect timer in background; syncs immediately on resume.
    _stepsFlushTimer?.cancel();
    _stepsFlushTimer = null;
    await flushLocationToDatabase();
  }

  void _setTrackingMode(TrackingMode nextMode) {
    if (_trackingMode == nextMode) return;
    debugPrint("🧭 Tracking mode changed: ${_trackingMode.name} → ${nextMode.name}");
    _trackingMode = nextMode;
    if (_isAppInForeground && _locationStarted) {
      _scheduleNextLocationTick();
    }
  }

  void _scheduleNextLocationTick() {
    _locationTimer?.cancel();
    _locationTimer = null;
    if (isClosed || !_locationStarted) return;
    if (!_isAppInForeground && _nativeGeofenceRegisteredWithBg) return;

    final interval = AdaptiveLocationPolicy.intervalForMode(
      _trackingMode,
      config: trackingConfig,
    );
    _locationTimer = Timer(interval, () {
      _locationTimer = null;
      if (isClosed || !_locationStarted) return;
      if (!_isAppInForeground && _nativeGeofenceRegisteredWithBg) return;
      unawaited(_sendLocationOnce());
    });
  }

  Future<void> _syncNativeAuthContext({String? caregiverId}) async {
    if (!NativeGeofenceService.isSupported) return;
    final session = supabase.auth.currentSession;
    final user = supabase.auth.currentUser;
    if (session == null || user == null) return;

    String? resolvedCaregiverId = caregiverId ?? _cachedCaregiverId;
    if (resolvedCaregiverId == null || resolvedCaregiverId.isEmpty) {
      try {
        resolvedCaregiverId = await _getCaregiverId().timeout(_networkTimeout);
        _cachedCaregiverId = resolvedCaregiverId;
      } catch (_) {}
    }

    final expiresAtMs = session.expiresAt != null
        ? session.expiresAt! * 1000
        : DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch;

    await NativeGeofenceService.configureAuthContext(
      supabaseUrl: AppConfig.supabaseUrl,
      supabaseAnonKey: AppConfig.supabaseAnonKey,
      userId: user.id,
      accessToken: session.accessToken,
      refreshToken: session.refreshToken,
      tokenExpiresAtMs: expiresAtMs,
      caregiverId: resolvedCaregiverId,
      role: 'receiver',
    );
  }

  Future<void> reconcilePendingTakenAlarms() async {
    if (_isReconcilingTakenAlarms || isClosed) return;
    _isReconcilingTakenAlarms = true;

    try {
      final user = supabase.auth.currentUser;
      if (user == null) return;

      final taskRepo = Get.isRegistered<TaskRepository>()
          ? Get.find<TaskRepository>()
          : TaskRepository(supabase: supabase);

      // Fetch remote tasks at most ONCE across both durable outbox fallback and legacy queue.
      List<TaskModel>? sharedRemoteTasks;
      bool sharedTasksLoaded = false;
      Future<List<TaskModel>> loadRemoteTasksOnce() async {
        if (sharedTasksLoaded) return sharedRemoteTasks ?? const [];
        sharedRemoteTasks = await taskRepo
            .getTasks(user.id, forceRemote: true)
            .timeout(_networkTimeout);
        sharedTasksLoaded = true;
        return sharedRemoteTasks!;
      }

      // 1. Flush the durable native dose outbox (taken / snoozed / dismissed / missed).
      bool anyTaskUpdated = await AlarmSyncService.flushPendingDoseEvents(
        supabase: supabase,
        userId: user.id,
        taskRepo: taskRepo,
        loadRemoteTasksOnce: loadRemoteTasksOnce,
        timeout: _networkTimeout,
      );

      // 2. Also drain any legacy `pending_taken_ids` using normalized root IDs.
      final pendingIds = await NativeAlarmService.getPendingTakenAlarmIds();
      if (pendingIds.isNotEmpty) {
        final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
        final confirmedIds = <String>[];
        List<TaskModel> tasks = const [];
        bool tasksLoadedRemotely = false;
        try {
          tasks = await loadRemoteTasksOnce();
          tasksLoadedRemotely = true;
        } catch (e) {
          debugPrint("Failed loading tasks during legacy alarm ack sync: $e");
        }

        for (final rawAlarmId in pendingIds) {
          final alarmId = rawAlarmId.trim();
          if (alarmId.isEmpty) {
            confirmedIds.add(rawAlarmId);
            continue;
          }
          final normalizedId = AlarmSyncService.normalizeRootId(alarmId);
          final taskId = int.tryParse(normalizedId);
          if (taskId != null) {
            if (!tasksLoadedRemotely) continue;
            final matchingTask = tasks.firstWhereOrNull((t) => t.id == taskId);
            if (matchingTask != null) {
              final updatedTask = TaskRepository.applyCompletionForDay(matchingTask, todayKey);
              final saved = await taskRepo.updateTask(taskId, updatedTask).timeout(_networkTimeout);
              if (saved != null) {
                confirmedIds.add(rawAlarmId);
                anyTaskUpdated = true;
              }
            } else {
              confirmedIds.add(rawAlarmId);
            }
          } else {
            confirmedIds.add(rawAlarmId);
          }
        }
        if (confirmedIds.isNotEmpty) {
          await NativeAlarmService.clearPendingTakenAlarmIds(confirmedIds);
        }
      }

      if (anyTaskUpdated && Get.isRegistered<TaskController>() && !isClosed) {
        unawaited(taskController.loadTasksForReceiver(user.id));
      }
    } catch (e) {
      debugPrint("reconcilePendingTakenAlarms error: $e");
    } finally {
      _isReconcilingTakenAlarms = false;
    }
  }

  Future<void> _flushPendingGeofenceEvents() async {
    if (!NativeGeofenceService.isSupported) return;
    final pending = await NativeGeofenceService.peekPendingEvents();
    if (pending.isEmpty) return;

    debugPrint("🔄 Flushing ${pending.length} queued native geofence event(s)");
    final user = supabase.auth.currentUser;
    if (user == null) return;

    List<String> caregiverIds;
    try {
      caregiverIds = await _getCaregiverIds().timeout(_networkTimeout);
    } catch (_) {
      caregiverIds = _cachedCaregiverIds;
    }

    final deliveryKey = CacheService.userKey(user.id, 'geofence_event_delivery');
    final retryKey = CacheService.userKey(user.id, 'geofence_event_retries');
    Map<String, List<String>> deliveredByEvent = {};
    Map<String, int> retryByEvent = {};
    try {
      final cachedDel = CacheService.instance.get<Map<String, dynamic>>(
        deliveryKey,
        fromJson: (j) => Map<String, dynamic>.from(j as Map),
      );
      if (cachedDel != null) {
        cachedDel.data.forEach((k, v) {
          if (v is List) {
            deliveredByEvent[k] = v.map((e) => e.toString()).toList();
          }
        });
      }
      final cachedRet = CacheService.instance.get<Map<String, dynamic>>(
        retryKey,
        fromJson: (j) => Map<String, dynamic>.from(j as Map),
      );
      if (cachedRet != null) {
        cachedRet.data.forEach((k, v) {
          final parsed = (v as num?)?.toInt();
          if (parsed != null) retryByEvent[k] = parsed;
        });
      }
    } catch (_) {}

    final nowUtc = DateTime.now().toUtc();
    final ackedIds = <String>[];

    for (final event in pending) {
      final eventId = event['event_id']?.toString() ?? '';
      final lat = (event['latitude'] as num?)?.toDouble();
      final lng = (event['longitude'] as num?)?.toDouble();
      final ts = event['timestamp']?.toString();
      final transition = event['transition']?.toString() ?? '';
      final isOutside = event['is_outside'] == true;
      final shouldAlert = event['should_alert'] == true;
      final geofenceId = event['geofence_id']?.toString() ?? '';

      // Skip events from another account cleanly (ack so queue never jams).
      final eventReceiverId = event['receiver_id']?.toString();
      if (eventReceiverId != null &&
          eventReceiverId.isNotEmpty &&
          eventReceiverId != user.id) {
        if (eventId.isNotEmpty) ackedIds.add(eventId);
        continue;
      }

      // Drop expired geofence events older than 24h.
      final parsedTs = ts != null ? DateTime.tryParse(ts)?.toUtc() : null;
      if (parsedTs != null && nowUtc.difference(parsedTs) > _geofenceEventTtl) {
        if (eventId.isNotEmpty) {
          ackedIds.add(eventId);
          deliveredByEvent.remove(eventId);
          retryByEvent.remove(eventId);
        }
        continue;
      }

      bool locationOk = true;
      if (lat != null && lng != null && AdaptiveLocationPolicy.isValidLatLng(lat, lng)) {
        try {
          await supabase.from('user_locations').upsert(
            {
              'user_id': user.id,
              'latitude': lat,
              'longitude': lng,
              'last_activity_at': DateTime.now().toUtc().toIso8601String(),
              'updated_at': (ts != null && ts.isNotEmpty)
                  ? ts
                  : DateTime.now().toUtc().toIso8601String(),
            },
            onConflict: 'user_id',
          ).timeout(_networkTimeout);
        } catch (e) {
          locationOk = false;
          AppLogger.warn('ReceiverDashboard', 'Failed flushing queued geofence location: $e');
        }
      }

      bool alertOk = true;
      if (shouldAlert) {
        if (caregiverIds.isEmpty) {
          // Drop cleanly when no caregivers are linked so queue never stalls indefinitely.
          alertOk = true;
        } else {
          final alreadySent = (deliveredByEvent[eventId] ?? const <String>[]).toSet();
          final targets = remainingGeofenceRecipients(
            caregiverIds: caregiverIds,
            deliveredIds: alreadySent,
          );
          if (targets.isEmpty) {
            alertOk = true;
          } else {
            final title = transition == 'EXIT' ? 'Safe Zone Alert!' : 'Safe Zone Update';
            final body = transition == 'EXIT'
                ? 'The receiver has left the safe zone.'
                : 'The receiver has returned to the safe zone.';
            final batch = await _notifyAllCaregiversBatch(
              caregiverIds: targets,
              title: title,
              body: body,
              type: 'location_alert',
              extraData: {
                'transition': transition,
                'is_outside': isOutside.toString(),
                if (geofenceId.isNotEmpty) 'geofence_id': geofenceId,
              },
            );
            final failedSet = batch.failedRecipientIds.toSet();
            for (final tid in targets) {
              if (!failedSet.contains(tid)) {
                alreadySent.add(tid);
              }
            }
            if (eventId.isNotEmpty && alreadySent.isNotEmpty) {
              deliveredByEvent[eventId] = alreadySent.toList();
            }
            alertOk = batch.allDelivered;
          }
        }
      }

      if (locationOk && alertOk && eventId.isNotEmpty) {
        ackedIds.add(eventId);
        deliveredByEvent.remove(eventId);
        retryByEvent.remove(eventId);
      } else if (eventId.isNotEmpty) {
        final nextRetry = (retryByEvent[eventId] ?? 0) + 1;
        if (nextRetry >= _maxGeofenceEventRetries) {
          AppLogger.warn(
            'ReceiverDashboard',
            'Dropping geofence event $eventId after $_maxGeofenceEventRetries retries',
          );
          ackedIds.add(eventId);
          deliveredByEvent.remove(eventId);
          retryByEvent.remove(eventId);
        } else {
          retryByEvent[eventId] = nextRetry;
        }
      }
    }

    try {
      if (deliveredByEvent.isEmpty) {
        await CacheService.instance.remove(deliveryKey);
      } else {
        await CacheService.instance.set(deliveryKey, deliveredByEvent);
      }
      if (retryByEvent.isEmpty) {
        await CacheService.instance.remove(retryKey);
      } else {
        await CacheService.instance.set(retryKey, retryByEvent);
      }
    } catch (_) {}

    if (ackedIds.isNotEmpty) {
      await NativeGeofenceService.ackPendingEvents(ackedIds);
      debugPrint("✅ Acked ${ackedIds.length}/${pending.length} queued geofence event(s)");
    }
  }

  Future<void> _syncNativeGeofenceFromCacheOrServer() {
    if (!NativeGeofenceService.isSupported) return Future.value();
    final inFlight = _geofenceSyncInFlight;
    if (inFlight != null) return inFlight;

    final future = _doSyncNativeGeofenceFromCacheOrServer();
    _geofenceSyncInFlight = future;
    return future.whenComplete(() {
      if (identical(_geofenceSyncInFlight, future)) {
        _geofenceSyncInFlight = null;
      }
    });
  }

  Future<void> _doSyncNativeGeofenceFromCacheOrServer() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    try {
      final res = await supabase
          .from('geofences')
          .select()
          .eq('receiver_id', user.id)
          .order('updated_at', ascending: false)
          .limit(1)
          .maybeSingle();

      final cacheKey = CacheService.userKey(user.id, 'geofence');
      if (res == null) {
        _cachedGeofence = {'empty': true};
        _geofenceCachedAt = DateTime.now();
        _nativeGeofenceRegisteredWithBg = false;
        _hasExitedSafeZone = false;
        _safeZoneState = const SafeZoneEvalState(geofenceId: '');
        try {
          await CacheService.instance.set(cacheKey, {'empty': true});
          await CacheService.instance.remove(CacheService.userKey(user.id, 'safe_zone_state'));
        } catch (_) {}
        await NativeGeofenceService.removeGeofence();
        return;
      }

      _cachedGeofence = res;
      _geofenceCachedAt = DateTime.now();
      try {
        await CacheService.instance.set(cacheKey, res);
      } catch (_) {}

      await _registerNativeGeofence(user.id, res);
    } catch (e) {
      debugPrint("⚠️ Native geofence sync failed; attempting restore: $e");
      await NativeGeofenceService.restoreGeofence();
    }
  }

  Future<void> _registerNativeGeofence(
    String userId,
    Map<String, dynamic> geofence,
  ) async {
    if (!NativeGeofenceService.isSupported) return;
    final lat = (geofence['latitude'] as num?)?.toDouble();
    final lng = (geofence['longitude'] as num?)?.toDouble();
    final radius = (geofence['radius'] as num?)?.toInt();
    final geofenceId = geofence['id']?.toString() ?? 'gf_$userId';
    if (lat == null || lng == null || radius == null) return;

    final updatedRaw = geofence['updated_at']?.toString();
    final updatedMs = updatedRaw != null
        ? DateTime.tryParse(updatedRaw)?.millisecondsSinceEpoch
        : null;

    final result = await NativeGeofenceService.registerGeofence(
      geofenceId: geofenceId,
      receiverId: userId,
      latitude: lat,
      longitude: lng,
      radius: radius,
      updatedAtMs: updatedMs,
      caregiverId: _cachedCaregiverId,
    );

    _nativeGeofenceRegisteredWithBg = result.isSuccess;
    debugPrint("🛡️ Native geofence register result: ${result.status} (${result.message ?? 'ok'})");

    if (result.needsFinePermission) {
      locationIsApproximateOnly.value = true;
      locationStatusMessage.value = "Precise location needed for Safe Zone alerts";
      hasLocationIssue.value = true;
      if (!_promptedPreciseLocation && !isClosed) {
        _promptedPreciseLocation = true;
        _maybePromptPreciseLocationRationale();
      }
    } else if (result.isSuccess) {
      locationIsApproximateOnly.value = false;
    }

    if (result.needsBackgroundPermission && !_promptedBackgroundPermission && !isClosed) {
      _promptedBackgroundPermission = true;
      _maybePromptBackgroundLocationRationale();
    }
  }

  void _maybePromptPreciseLocationRationale() {
    if (Get.isDialogOpen == true || Get.context == null) return;
    Get.dialog(
      AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Precise Location Needed'),
        content: const Text(
          'ElderCare currently has only approximate location access. Safe Zone alerts require "Precise location" in Settings so we can reliably detect exits without false alarms.',
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: const Text('Not Now'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7AB7A7),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              Get.back();
              await openAppSettings();
            },
            child: const Text('Open Settings'),
          ),
        ],
      ),
    );
  }

  void _maybePromptBackgroundLocationRationale() {
    if (Get.isDialogOpen == true || Get.context == null) return;
    Get.dialog(
      AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Background Location Disclosure'),
        content: const Text(
          'ElderCare collects location data to enable Safe Zone alerts for your linked caregiver even when the app is closed or not in use.\n\n'
          'You can pause sharing or revoke permission anytime from your dashboard or Android Settings.',
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: const Text('Not Now'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7AB7A7),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () async {
              Get.back();
              await Permission.locationAlways.request();
              if (!isClosed) {
                await _syncNativeGeofenceFromCacheOrServer();
              }
            },
            child: const Text('I Agree & Allow'),
          ),
        ],
      ),
    );
  }

  /// Explicit pre-tracking informed consent gate (REL-09, DPDP Sec 6 / Rule 3).
  Future<void> promptTrackingConsent({bool force = false}) async {
    final user = supabase.auth.currentUser;
    if (user == null || isClosed) return;
    if (!force && (_promptedTrackingConsent || Get.isDialogOpen == true || Get.context == null)) {
      return;
    }
    _promptedTrackingConsent = true;

    final accepted = await Get.dialog<bool>(
      AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Consent to Share Care Data'),
        content: const SingleChildScrollView(
          child: Text(
            'ElderCare shares the following with your linked caregiver(s) to coordinate care:\n\n'
            '• Location & Safe Zone enter/exit alerts (including when closed, if you allow "All the time")\n'
            '• Daily step count (only if you allow Health Connect)\n'
            '• Daily mood check-ins, battery level & task completions\n'
            '• SOS alerts when you press SOS (not a replacement for 112)\n\n'
            'You can pause sharing, unlink any caregiver, or delete your account anytime.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: false),
            child: const Text('Not Now'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7AB7A7),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => Get.back(result: true),
            child: const Text('I Consent'),
          ),
        ],
      ),
      barrierDismissible: false,
    );

    if (accepted == true) {
      await ConsentService.recordConsent(
        userId: user.id,
        purpose: 'location_and_care_sharing',
        granted: true,
      );
      hasTrackingConsent.value = true;
      isSharingPaused.value = false;
      await startAutomaticLocationSharing();
    } else {
      await ConsentService.recordConsent(
        userId: user.id,
        purpose: 'location_and_care_sharing',
        granted: false,
      );
      hasTrackingConsent.value = false;
      isSharingLocation.value = false;
      locationStatusMessage.value = "Sharing off — consent required";
    }
  }

  /// Allows the elder to pause or resume location sharing anytime (REL-09).
  Future<void> togglePauseSharing() async {
    final user = supabase.auth.currentUser;
    if (user == null || isClosed) return;

    if (!hasTrackingConsent.value) {
      await promptTrackingConsent(force: true);
      return;
    }

    final pause = !isSharingPaused.value;
    await ConsentService.setSharingPaused(userId: user.id, paused: pause);
    isSharingPaused.value = pause;

    if (pause) {
      _locationTimer?.cancel();
      _locationTimer = null;
      _locationStarted = false;
      _cleanupTrackingChannel();
      isSharingLocation.value = false;
      hasLocationIssue.value = false;
      locationStatusMessage.value = "Sharing paused by you";
      await NativeGeofenceService.removeGeofence();
      AppSnackbar.show(
        'Sharing Paused',
        'Location & Safe Zone sharing are paused. Tap Resume anytime.',
        snackPosition: SnackPosition.BOTTOM,
      );
    } else {
      locationStatusMessage.value = "Resuming sharing...";
      await startAutomaticLocationSharing();
      AppSnackbar.show(
        'Sharing Resumed',
        'Location & Safe Zone sharing are active again.',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  Future<bool> _showHealthConnectDisclosure() => showHealthConnectDisclosureDialog();

  /// Returns true ONLY when the receiver has active tracking consent and has
  /// not paused sharing (DPDP Sec 6 gate for non-SOS telemetry).
  bool _canShareTelemetry(String? userId) {
    if (userId == null || userId.isEmpty) return false;
    return ConsentService.hasActiveTrackingConsent(userId) &&
        !ConsentService.isSharingPaused(userId);
  }

  Future<void> _notifyCaregiverAppOpened() async {
    try {
      final uid = supabase.auth.currentUser?.id;
      if (uid == null || uid.isEmpty) return;
      if (!_canShareTelemetry(uid)) {
        debugPrint("⏭️ Skipping app_opened notification (consent missing or sharing paused)");
        return;
      }

      final debounceKey = CacheService.userKey(uid, 'last_app_opened_notify');
      DateTime? lastSent;
      try {
        lastSent = CacheService.instance.getTimestamp(debounceKey);
      } catch (_) {}

      if (!shouldNotifyAppOpened(lastSentAt: lastSent, now: DateTime.now())) {
        debugPrint("⏭️ Skipping app_opened notification (6h debounce active)");
        return;
      }

      final caregiverIds = await _getCaregiverIds().timeout(_networkTimeout);
      if (caregiverIds.isNotEmpty) {
        final delivered = await _notifyAllCaregivers(
          caregiverIds: caregiverIds,
          title: "Receiver Online",
          body: "The care receiver has just opened the app.",
          type: "app_opened",
        );
        if (delivered) {
          try {
            await CacheService.instance.set(debounceKey, {'sent': true});
          } catch (_) {}
        }
      }
    } catch (e) {
      debugPrint("⚠️ Failed to notify caregiver on app open: $e");
    }
  }

  /// Marks controller as logging out so [onClose] never fires an unawaited
  /// Postgres upsert that races with `supabase.auth.signOut()`.
  void prepareForLogout() {
    _skipFlushOnClose = true;
    _locationTimer?.cancel();
    _locationTimer = null;
    _stepsFlushTimer?.cancel();
    _stepsFlushTimer = null;
  }

  @override
  void onClose() {
    debugPrint("🧹 ReceiverDashboardController disposed");
    NativeGeofenceService.setTransitionListener(null);
    _authStateSub?.cancel();
    if (!_skipFlushOnClose) {
      final uid = supabase.auth.currentUser?.id;
      if (_canShareTelemetry(uid)) {
        flushLocationToDatabase();
      }
    }
    _cleanupTrackingChannel();
    _stepsFlushTimer?.cancel();
    _stepsFlushTimer = null;
    _locationTimer?.cancel();
    _locationTimer = null;
    super.onClose();
  }

  
  // DASHBOARD LOAD
  
  Future<void> loadDashboard() async {
    if (isLoading.value) return;

    var hasUser = false;
    try {
      isLoading.value = true;
      debugPrint("🔄 Loading receiver dashboard");

      final user = supabase.auth.currentUser;
      if (user == null) {
        debugPrint("❌ No authenticated user");
        return;
      }
      hasUser = true;

      final userRepo = Get.isRegistered<UserRepository>()
          ? Get.find<UserRepository>()
          : UserRepository();

      await Future.wait([
        _runGuarded('userProfile', () async {
          final profile = await userRepo.getUser(user.id);
          userName.value = profile?.fullName ?? '';
        }),
        _runGuarded('checkTodayMood', checkTodayMood),
        _runGuarded('syncDeviceStatus', syncDeviceStatus),
        _runGuarded('refreshDeviceConnectionStatus', refreshDeviceConnectionStatus),
        _runGuarded(
          'loadEvents',
          () => Get.find<EventsController>().loadEventsForReceiver(user.id),
        ),
        _runGuarded(
          'loadTasks',
          () => taskController.loadTasksForReceiver(user.id),
        ),
      ]);

      debugPrint("✅ Dashboard load complete");
    } catch (e) {
      debugPrint("❌ ReceiverDashboard load error: $e");
    } finally {
      isLoading.value = false;
    }

    // Start hardware/permission services after releasing the loading spinner
    // so slow GPS fixes, OS prompts, or Health Connect never block the UI.
    if (hasUser && !isClosed) {
      final uid = supabase.auth.currentUser?.id;
      if (uid == null || uid.isEmpty) return;
      unawaited(ConsentService.hydrateFromRemote(uid));
      hasTrackingConsent.value = ConsentService.hasActiveTrackingConsent(uid);
      isSharingPaused.value = ConsentService.isSharingPaused(uid);

      if (uid.isNotEmpty) {
        unawaited(AlarmSyncService.syncAllAlarmsToDevice(userId: uid, supabase: supabase));
        unawaited(AlarmSyncService.checkAndReportAlarmReadiness(supabase: supabase, userId: uid));
      }
      // Run permission prompts strictly one at a time so older users never face
      // stacked OS dialogs (A11Y-09).
      unawaited(_runSequentialPermissionSetup());
    }
  }

  Future<void> _runSequentialPermissionSetup() async {
    await _maybePromptNotificationPermission();
    if (isClosed) return;

    if (!hasTrackingConsent.value) {
      locationStatusMessage.value = "Sharing off — consent required";
      isSharingLocation.value = false;
      await promptTrackingConsent();
    } else if (isSharingPaused.value) {
      locationStatusMessage.value = "Sharing paused by you";
      isSharingLocation.value = false;
    } else {
      await startAutomaticLocationSharing();
    }
    if (isClosed) return;

    await startStepTracking(interactive: true);
  }

  Future<void> _maybePromptNotificationPermission() async {
    if (_promptedNotificationPermission || isClosed) return;
    _promptedNotificationPermission = true;
    try {
      final alreadyGranted = await NotificationService.hasPermission();
      if (alreadyGranted || isClosed) return;
      if (Get.context != null && Get.isDialogOpen != true) {
        final agreed = await Get.dialog<bool>(
          AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Text('Allow Medicine & SOS Alerts'),
            content: const Text(
              'ElderCare needs notification permission so medicine alarms, reminders, and messages from your caregiver can reach you on time.',
            ),
            actions: [
              TextButton(
                style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
                onPressed: () => Get.back(result: false),
                child: const Text('Not Now'),
              ),
              const SizedBox(width: 12),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF7AB7A7),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(80, 48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => Get.back(result: true),
                child: const Text('Allow'),
              ),
            ],
          ),
          barrierDismissible: false,
        );
        if (agreed != true || isClosed) return;
      }
      await NotificationService.requestPermissionIfNeeded();
    } catch (e) {
      debugPrint('⚠️ Notification permission setup skipped: $e');
    }
  }
  
  // DEVICE STATUS
  
  Future<void> syncDeviceStatus() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    final level = await _battery.batteryLevel;
    final chargingState = await _battery.batteryState;

    batteryLevel.value = level;
    isCharging.value = chargingState == BatteryState.charging;

    // Gate remote device telemetry upload behind active consent & not paused.
    if (!_canShareTelemetry(user.id)) {
      debugPrint("⏭️ Skipping device_status upload (consent missing or sharing paused)");
      return;
    }

    final syncKey = CacheService.userKey(user.id, 'last_device_sync');
    if (lastDeviceSync == null) {
      try {
        lastDeviceSync = CacheService.instance.getTimestamp(syncKey);
      } catch (_) {}
    }

    if (lastDeviceSync != null &&
        DateTime.now().difference(lastDeviceSync!).inMinutes < 5) {
      return;
    }

    await supabase.from('device_status').upsert(
      {
        'user_id': user.id,
        'battery_level': level,
        'charging': isCharging.value,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      onConflict: 'user_id',
    ).timeout(_networkTimeout);

    // Record sync time ONLY after upsert succeeds so offline failures retry cleanly.
    lastDeviceSync = DateTime.now();
    try {
      await CacheService.instance.set(syncKey, {'synced': true});
    } catch (_) {}

    if (Get.isRegistered<ActivityController>()) {
      Get.find<ActivityController>().markActive(syncToServer: false);
    }

    debugPrint("🔋 Battery: $level% | Charging: ${isCharging.value}");
  }

  Future<void> refreshDeviceConnectionStatus() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    final res = await supabase
        .from('device_status')
        .select('updated_at')
        .eq('user_id', user.id)
        .maybeSingle()
        .timeout(_networkTimeout);

    if (res == null) {
      isDeviceConnected.value = false;
      debugPrint("📡 Device offline");
      return;
    }

    final last = AdaptiveLocationPolicy.parseServerTimestampToLocal(
      res['updated_at']?.toString(),
    );
    if (last == null) {
      isDeviceConnected.value = false;
      return;
    }
    isDeviceConnected.value =
        DateTime.now().difference(last).inMinutes <= 10;

    debugPrint("📡 Device connected: ${isDeviceConnected.value}");
  }

  
  // LOCATION SHARING (LOGGED)
  
  Future<void> startAutomaticLocationSharing({bool interactive = true}) async {
    if (_locationStarted || _isStartingLocation || isClosed) return;
    _isStartingLocation = true;

    try {
      debugPrint("📍 Starting location sharing (interactive=$interactive)");

      final user = supabase.auth.currentUser;
      if (user == null) return;

      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        locationStatusMessage.value = "Turn on GPS to share location";
        hasLocationIssue.value = true;
        if (interactive && !_promptedLocationSettings) {
          _promptedLocationSettings = true;
          await Geolocator.openLocationSettings();
          serviceEnabled = await Geolocator.isLocationServiceEnabled();
        }
        if (!serviceEnabled) {
          debugPrint("❌ Location still disabled (will retry on resume)");
          return;
        }
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied && interactive) {
        if (!_promptedFineLocationRationale) {
          _promptedFineLocationRationale = true;
          final agreed = await _showFineLocationRationaleDialog();
          if (!agreed) {
            locationStatusMessage.value = "Location permission needed for safety sharing";
            hasLocationIssue.value = true;
            return;
          }
        }
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.deniedForever) {
        locationPermissionDeniedForever.value = true;
        locationStatusMessage.value = "Location permission blocked — open Settings to enable";
        hasLocationIssue.value = true;
        debugPrint("❌ Location permission denied forever");
        return;
      }

      if (permission == LocationPermission.denied) {
        locationPermissionDeniedForever.value = false;
        locationStatusMessage.value = "Location permission denied";
        hasLocationIssue.value = true;
        debugPrint("❌ Location permission denied");
        return;
      }

      if (isClosed || supabase.auth.currentUser?.id != user.id) return;

      debugPrint("✅ Location permission granted: $permission");
      locationPermissionDeniedForever.value = false;
      hasLocationIssue.value = false;
      _locationStarted = true;
      isSharingLocation.value = true;
      locationStatusMessage.value = "Sharing location";

      _initTrackingChannel(user.id);

      if (Get.isRegistered<ReceiverLocationController>()) {
        Get.find<ReceiverLocationController>().cancelTrackingIfDashboardActive();
      }

      _scheduleNextLocationTick();

      unawaited(_syncNativeAuthContext().then((_) async {
        await _flushPendingGeofenceEvents();
        await _syncNativeGeofenceFromCacheOrServer();
      }));
      unawaited(_sendLocationOnce());
    } catch (e) {
      debugPrint("❌ Location sharing setup error: $e");
    } finally {
      _isStartingLocation = false;
    }
  }

  Future<bool> _showFineLocationRationaleDialog() async {
    if (Get.context == null || isClosed) return true;
    final result = await Get.dialog<bool>(
      AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Share Location with Caregiver'),
        content: const Text(
          'ElderCare shares your precise location with your linked caregiver so they can check on you and receive Safe Zone or SOS alerts.',
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: false),
            child: const Text('Not Now'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF7AB7A7),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            onPressed: () => Get.back(result: true),
            child: const Text('Continue'),
          ),
        ],
      ),
      barrierDismissible: false,
    );
    return result == true;
  }

  Future<void> openLocationPermissionSettings() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      await Geolocator.openLocationSettings();
    } else {
      await openAppSettings();
    }
  }

  void _initTrackingChannel(String userId) {
    if (_trackingChannel != null) return;
    try {
      _trackingChannel = supabase.channel(
        'tracking:$userId',
        opts: const RealtimeChannelConfig(private: true),
      );
      _trackingChannel!.subscribe();
      debugPrint("📡 Tracking broadcast channel subscribed: tracking:$userId");
    } catch (e) {
      debugPrint("⚠️ Failed to initialize tracking broadcast channel: $e");
    }
  }

  void _cleanupTrackingChannel() {
    if (_trackingChannel != null) {
      try {
        _trackingChannel!.unsubscribe();
        supabase.removeChannel(_trackingChannel!);
      } catch (_) {}
      _trackingChannel = null;
    }
  }

  Future<void> _syncLocationToPostgres(
    String userId,
    double lat,
    double lng, {
    DateTime? fixTimestampUtc,
    bool isLifecycleFlush = false,
  }) async {
    if (_isSyncingLocationToDb) return;
    final now = DateTime.now();

    final shouldWrite = AdaptiveLocationPolicy.shouldWriteLocationToDb(
      lat: lat,
      lng: lng,
      lastDbLat: _lastDbLatitude,
      lastDbLng: _lastDbLongitude,
      lastDbSyncAt: _lastDbLocationSync,
      nextRetryAllowedAt: _nextDbRetryAllowedAt,
      now: now,
      isDirty: _locationDirty,
      isLifecycleFlush: isLifecycleFlush,
      config: trackingConfig,
    );

    if (!shouldWrite) {
      return;
    }

    _isSyncingLocationToDb = true;
    try {
      // Never lie about the fix age: store the real GPS fix timestamp in `updated_at`.
      final fixIso = (fixTimestampUtc ?? now).toUtc().toIso8601String();
      final nowIso = now.toUtc().toIso8601String();
      await supabase.from('user_locations').upsert(
        {
          'user_id': userId,
          'latitude': lat,
          'longitude': lng,
          'last_activity_at': nowIso,
          'updated_at': fixIso,
        },
        onConflict: 'user_id',
      ).timeout(_networkTimeout);

      _lastDbLocationSync = now;
      _lastDbLatitude = lat;
      _lastDbLongitude = lng;
      _locationDirty = false;
      _nextDbRetryAllowedAt = null;

      if (Get.isRegistered<ActivityController>()) {
        final actCtrl = Get.find<ActivityController>();
        actCtrl.recordServerSync(now);
        actCtrl.markActive(syncToServer: false);
      }
      debugPrint("💾 Location synced to Postgres (flush=$isLifecycleFlush, fix=$fixIso)");
    } catch (e) {
      // Retain dirty flag and apply retry backoff to avoid hammering Supabase when offline.
      _locationDirty = true;
      _nextDbRetryAllowedAt = now.add(trackingConfig.dbFailureRetryCooldown);
      debugPrint("⚠️ Location DB sync failed (will retry after backoff): $e");
    } finally {
      _isSyncingLocationToDb = false;
    }
  }

  Future<void> flushLocationToDatabase() async {
    final user = supabase.auth.currentUser;
    if (user == null || !_canShareTelemetry(user.id)) return;
    if (_lastLatitude != null && _lastLongitude != null) {
      await _syncLocationToPostgres(
        user.id,
        _lastLatitude!,
        _lastLongitude!,
        fixTimestampUtc: _lastFixTimestamp,
        isLifecycleFlush: true,
      );
    }
  }

  Future<void> _sendLocationOnce() async {
    if (_isSendingLocation || isClosed) return;
    _isSendingLocation = true;

    try {
      final user = supabase.auth.currentUser;
      if (user == null) return;

      final accuracy = AdaptiveLocationPolicy.accuracyForMode(_trackingMode);
      Position? position;
      bool usedLastKnown = false;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: LocationSettings(
            accuracy: accuracy,
            timeLimit: _locationTimeout,
          ),
        );
      } catch (e) {
        debugPrint("⚠️ getCurrentPosition (${accuracy.name}) timed out/failed ($e)");
        if (accuracy != LocationAccuracy.high) {
          try {
            debugPrint("📍 Retrying getCurrentPosition with high accuracy (GPS)");
            position = await Geolocator.getCurrentPosition(
              locationSettings: const LocationSettings(
                accuracy: LocationAccuracy.high,
                timeLimit: _locationTimeout,
              ),
            );
          } catch (highErr) {
            debugPrint("⚠️ getCurrentPosition (high) timed out/failed ($highErr); trying last known position");
          }
        }
        if (position == null) {
          try {
            position = await Geolocator.getLastKnownPosition();
            usedLastKnown = position != null;
          } catch (lastErr) {
            debugPrint("⚠️ getLastKnownPosition failed: $lastErr");
          }
        }
      }

      // Guard against logout / account switch / disposal during async GPS wait.
      if (isClosed || supabase.auth.currentUser?.id != user.id) return;

      if (position == null ||
          !AdaptiveLocationPolicy.isValidLatLng(position.latitude, position.longitude)) {
        locationStatusMessage.value = "Waiting for GPS fix...";
        hasLocationIssue.value = true;
        debugPrint("⚠️ No valid location fix available for this tick");
        return;
      }

      // Preserve the REAL fix timestamp (never re-stamp a stale cached fix as DateTime.now()).
      final nowUtc = DateTime.now().toUtc();
      final fixTimestampUtc = position.timestamp.toUtc();
      final isFreshFix = !usedLastKnown ||
          AdaptiveLocationPolicy.isFixFresh(fixTimestampUtc, now: nowUtc);

      final fixIso = fixTimestampUtc.toIso8601String();

      // Evaluate movement-aware adaptive mode only using valid fixes.
      final evaluation = AdaptiveLocationPolicy.evaluateTrackingMode(
        isOutsideSafeZone: _hasExitedSafeZone,
        previousLat: _lastLatitude,
        previousLng: _lastLongitude,
        currentLat: position.latitude,
        currentLng: position.longitude,
        currentStationaryStreak: _stationaryStreak,
        config: trackingConfig,
      );
      _stationaryStreak = evaluation.stationaryStreak;
      _trackingMode = evaluation.mode;

      if (isFreshFix) {
        locationStatusMessage.value = "Sharing location";
        hasLocationIssue.value = false;
      } else {
        locationStatusMessage.value = "Using older GPS fix — move near window";
        hasLocationIssue.value = true;
      }
      _lastLatitude = position.latitude;
      _lastLongitude = position.longitude;
      _lastFixTimestamp = fixTimestampUtc;
      _locationDirty = true;

      debugPrint(
        "📍 Broadcasting location (${_trackingMode.name}, acc=${position.accuracy.round()}m, "
        "cached=$usedLastKnown, fresh=$isFreshFix, moved=${evaluation.displacementMeters?.round() ?? 0}m)",
      );

      // 1. WebSocket Broadcast to Caregiver (carries real fix timestamp so UI shows true age)
      try {
        _initTrackingChannel(user.id);
        await _trackingChannel?.sendBroadcastMessage(
          event: 'location_update',
          payload: {
            'latitude': position.latitude,
            'longitude': position.longitude,
            'accuracy': position.accuracy,
            'updated_at': fixIso,
          },
        );
        debugPrint("📡 Broadcasted location via WebSocket (fix=$fixIso)");
      } catch (e) {
        debugPrint("⚠️ Realtime broadcast error: $e");
      }

      // 2. Mark local activity without network write
      if (Get.isRegistered<ActivityController>()) {
        Get.find<ActivityController>().markActive(syncToServer: false);
      }

      // 3. Throttled, dirty-checked, distance-filtered Postgres backup write (with real fix time)
      await _syncLocationToPostgres(
        user.id,
        position.latitude,
        position.longitude,
        fixTimestampUtc: fixTimestampUtc,
      );

      // 4. Foreground geofence evaluation (skip stale cached fixes!)
      if (isFreshFix) {
        await _checkSafeZone(
          position.latitude,
          position.longitude,
          accuracyMeters: position.accuracy,
        );
      }

      debugPrint("📍 Location tick completed (next=${AdaptiveLocationPolicy.intervalForMode(_trackingMode, config: trackingConfig).inSeconds}s)");
    } catch (e) {
      debugPrint("⚠️ Location tick error: $e");
    } finally {
      _isSendingLocation = false;
      _scheduleNextLocationTick();
    }
  }

  Future<void> _loadSafeZoneStateIfNeeded(String userId) async {
    if (_safeZoneStateLoaded) return;
    _safeZoneStateLoaded = true;
    try {
      final stateKey = CacheService.userKey(userId, 'safe_zone_state');
      final cached = CacheService.instance.get<Map<String, dynamic>>(
        stateKey,
        fromJson: (j) => Map<String, dynamic>.from(j as Map),
      );
      if (cached != null) {
        _safeZoneState = SafeZoneEvalState.fromJson(cached.data);
        _hasExitedSafeZone = _safeZoneState.isOutside;
      }
    } catch (_) {}
  }

  Future<void> _persistSafeZoneState(String userId) async {
    try {
      final stateKey = CacheService.userKey(userId, 'safe_zone_state');
      await CacheService.instance.set(stateKey, _safeZoneState.toJson());
    } catch (_) {}
  }

  Future<void> _checkSafeZone(
    double lat,
    double lng, {
    double? accuracyMeters,
  }) async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    try {
      await _loadSafeZoneStateIfNeeded(user.id);
      final cacheKey = CacheService.userKey(user.id, 'geofence');

      // 1. Read from local in-memory cache first
      if (!_isGeofenceMemoryValid) {
        // 2. Read from CacheService disk cache
        try {
          final diskCached = CacheService.instance.get<Map<String, dynamic>>(
            cacheKey,
            maxAge: _geofenceTtl,
            fromJson: (json) => Map<String, dynamic>.from(json as Map),
          );
          if (diskCached != null && !diskCached.isStale) {
            _cachedGeofence = diskCached.data;
            _geofenceCachedAt = diskCached.timestamp;
          }
        } catch (_) {}
      }

      // 3. Only fetch from Supabase if cache is empty or expired
      if (!_isGeofenceMemoryValid) {
        final res = await supabase
            .from('geofences')
            .select()
            .eq('receiver_id', user.id)
            .order('updated_at', ascending: false)
            .limit(1)
            .maybeSingle();

        if (res == null) {
          _cachedGeofence = {'empty': true};
          _geofenceCachedAt = DateTime.now();
          _nativeGeofenceRegisteredWithBg = false;
          _hasExitedSafeZone = false;
          _safeZoneState = const SafeZoneEvalState(geofenceId: '');
          try {
            await CacheService.instance.set(cacheKey, {'empty': true});
            await CacheService.instance.remove(CacheService.userKey(user.id, 'safe_zone_state'));
          } catch (_) {}
          await NativeGeofenceService.removeGeofence();
          return;
        }

        _cachedGeofence = res;
        _geofenceCachedAt = DateTime.now();
        try {
          await CacheService.instance.set(cacheKey, res);
        } catch (_) {}
        await _registerNativeGeofence(user.id, res);
      }

      if (_cachedGeofence == null || _cachedGeofence!['empty'] == true) {
        return;
      }

      final double sLat = (_cachedGeofence!['latitude'] as num).toDouble();
      final double sLng = (_cachedGeofence!['longitude'] as num).toDouble();
      final num? rawRadius = _cachedGeofence!['radius'] as num?;
      final String geofenceId = _cachedGeofence!['id']?.toString() ?? 'gf_${user.id}';

      final eval = SafeZoneEvaluator.evaluate(
        geofenceId: geofenceId,
        centerLat: sLat,
        centerLng: sLng,
        rawRadiusMeters: rawRadius,
        fixLat: lat,
        fixLng: lng,
        accuracyMeters: accuracyMeters,
        currentState: _safeZoneState,
        now: DateTime.now(),
      );

      if (eval.invalidZone) {
        debugPrint("⚠️ Ignoring invalid geofence config (id=$geofenceId, r=$rawRadius)");
        return;
      }
      if (eval.ignoredForLowAccuracy) {
        debugPrint("⚠️ Skipping Safe Zone eval due to low GPS accuracy (${accuracyMeters?.round()}m)");
        return;
      }

      final previousOutside = _safeZoneState.isOutside;
      _safeZoneState = eval.nextState;
      _hasExitedSafeZone = eval.nextState.isOutside;
      unawaited(_persistSafeZoneState(user.id));

      if (_hasExitedSafeZone) {
        _setTrackingMode(TrackingMode.breach);
      } else if (previousOutside) {
        _stationaryStreak = 0;
        _setTrackingMode(TrackingMode.moving);
      }

      // When native Android GeofencingClient is active with background permission,
      // avoid sending duplicate transition alerts from the foreground Dart timer.
      if (_nativeGeofenceRegisteredWithBg) {
        return;
      }

      if (eval.shouldNotify && eval.transition != SafeZoneTransition.none) {
        final caregiverIds = await _getCaregiverIds();
        if (caregiverIds.isNotEmpty) {
          final isExit = eval.transition == SafeZoneTransition.exit;
          await _notifyAllCaregivers(
            caregiverIds: caregiverIds,
            title: isExit ? "Safe Zone Alert!" : "Safe Zone Update",
            body: isExit
                ? "The receiver has left the safe zone."
                : "The receiver has returned to the safe zone.",
            type: "location_alert",
            extraData: {
              'transition': isExit ? 'EXIT' : 'ENTER',
              'is_outside': isExit.toString(),
              'geofence_id': geofenceId,
            },
          );
        }
      }
    } catch (e) {
      debugPrint("Geofence check error: $e");
    }
  }

  
  // STEPS

  final Health _health = Health();

  String _hcPromptedKey(String userId) =>
      CacheService.userKey(userId, 'health_connect_prompted');
  String _hcOsRequestedKey(String userId) =>
      CacheService.userKey(userId, 'health_connect_os_requested');

  bool _hasPromptedHealthConnect(String userId) {
    final cached = CacheService.instance.get<Map<String, dynamic>>(
      _hcPromptedKey(userId),
      fromJson: (j) => Map<String, dynamic>.from(j as Map),
    );
    return cached?.data['prompted'] == true;
  }

  Future<void> _markHealthConnectPrompted(String userId) async {
    _healthDialogShown = true;
    await CacheService.instance.set(_hcPromptedKey(userId), {'prompted': true});
  }

  bool _hasRequestedHealthConnectOs(String userId) {
    final cached = CacheService.instance.get<Map<String, dynamic>>(
      _hcOsRequestedKey(userId),
      fromJson: (j) => Map<String, dynamic>.from(j as Map),
    );
    return cached?.data['requested'] == true;
  }

  Future<void> _markHealthConnectOsRequested(String userId) async {
    await CacheService.instance.set(_hcOsRequestedKey(userId), {'requested': true});
  }

  void _setHealthConnectDisconnected({
    required String message,
    required String subtitle,
    required String actionLabel,
  }) {
    hasHealthConnectIssue.value = true;
    healthConnectStatusMessage.value = message;
    healthConnectSubtitle.value = subtitle;
    healthConnectActionLabel.value = actionLabel;
  }

  Future<void> startStepTracking({bool interactive = false}) async {
    if (_stepsStarted || _isStartingSteps || isClosed) return;
    _isStartingSteps = true;

    final user = supabase.auth.currentUser;
    if (user == null) {
      _isStartingSteps = false;
      return;
    }

    final shouldAutoPrompt =
        interactive && !_healthDialogShown && !_hasPromptedHealthConnect(user.id);

    try {
      // Check Health Connect SDK availability via structured API (not brittle error strings).
      final sdkStatus = await _health.getHealthConnectSdkStatus();
      if (sdkStatus != null && sdkStatus != HealthConnectSdkStatus.sdkAvailable) {
        final needsUpdate = sdkStatus ==
            HealthConnectSdkStatus.sdkUnavailableProviderUpdateRequired;
        _setHealthConnectDisconnected(
          message: needsUpdate
              ? "Health Connect needs an update"
              : "Step tracking is off",
          subtitle: needsUpdate
              ? "Optional · Tap to update"
              : "Optional · Health Connect not installed",
          actionLabel: needsUpdate ? "Update" : "Install",
        );
        if (shouldAutoPrompt && !isClosed) {
          await _markHealthConnectPrompted(user.id);
          await showHealthConnectDialog(needsUpdate: needsUpdate);
        }
        return;
      }

      // Check existing permission first without interrupting the user.
      final types = [HealthDataType.STEPS];
      final alreadyGranted = await _health.hasPermissions(types);
      bool granted = alreadyGranted == true;

      if (!granted) {
        if (shouldAutoPrompt && !isClosed) {
          await _markHealthConnectPrompted(user.id);
          final disclosed = await _showHealthConnectDisclosure();
          if (disclosed && !isClosed) {
            await _markHealthConnectOsRequested(user.id);
            granted = await _health.requestAuthorization(types);
          }
        }
      }

      if (!granted) {
        _setHealthConnectDisconnected(
          message: "Step tracking is off",
          subtitle: "Optional · Tap to allow in Health Connect",
          actionLabel: "Enable",
        );
        debugPrint("ℹ️ Health Connect step access not enabled");
        return;
      }

      if (isClosed) return;

      hasHealthConnectIssue.value = false;
      healthConnectStatusMessage.value = "";
      _stepsStarted = true;
      debugPrint("✅ Health permission granted");

      // fetch steps immediately
      await _fetchTodaySteps();

      // refresh periodically while foregrounded (20 min interval; unchanged counts skipped)
      _startStepSyncTimer();

      debugPrint("🚶 Health step tracking started");
    } catch (e) {
      debugPrint("❌ Health step tracking error: $e");
      _setHealthConnectDisconnected(
        message: "Step tracking unavailable",
        subtitle: "Optional · Tap to check Health Connect",
        actionLabel: "Open",
      );

      if (shouldAutoPrompt &&
          !isClosed &&
          e.toString().toLowerCase().contains("health connect")) {
        await _markHealthConnectPrompted(user.id);
        await showHealthConnectDialog();
      }
    } finally {
      _isStartingSteps = false;
    }
  }

  /// Triggered when the care receiver explicitly taps the Health Connect banner.
  /// Navigates directly to Health Connect permissions when available and already
  /// prompted, or opens the matching install/disclosure dialog otherwise.
  Future<void> openHealthConnectPermissions() async {
    final user = supabase.auth.currentUser;
    if (user == null || isClosed) return;

    try {
      final sdkStatus = await _health.getHealthConnectSdkStatus();
      if (sdkStatus != null && sdkStatus != HealthConnectSdkStatus.sdkAvailable) {
        await _markHealthConnectPrompted(user.id);
        await showHealthConnectDialog(
          needsUpdate: sdkStatus ==
              HealthConnectSdkStatus.sdkUnavailableProviderUpdateRequired,
        );
        return;
      }

      final types = [HealthDataType.STEPS];
      final alreadyGranted = await _health.hasPermissions(types);
      if (alreadyGranted == true) {
        await startStepTracking(interactive: false);
        return;
      }

      // If we already triggered the OS prompt before, Android may suppress it
      // silently — jump directly to Health Connect's permissions screen instead.
      if (_hasRequestedHealthConnectOs(user.id)) {
        await openHealthConnectPermissionsScreen();
        return;
      }

      await _markHealthConnectPrompted(user.id);
      final disclosed = await _showHealthConnectDisclosure();
      if (!disclosed || isClosed) return;

      await _markHealthConnectOsRequested(user.id);
      final granted = await _health.requestAuthorization(types);
      if (granted) {
        await startStepTracking(interactive: false);
      } else {
        await openHealthConnectPermissionsScreen();
      }
    } catch (e) {
      debugPrint("Health Connect open permissions error: $e");
      await openHealthConnectPermissionsScreen();
    }
  }

  void _startStepSyncTimer() {
    _stepsFlushTimer?.cancel();
    _stepsFlushTimer = null;
    if (isClosed || !_stepsStarted || !_isAppInForeground) return;
    _stepsFlushTimer = Timer.periodic(
      _stepSyncInterval,
      (_) => _fetchTodaySteps(),
    );
  }

  /// Pure helper deciding whether a Health Connect step count requires a DB upsert.
  /// Delegates to [ReceiverStepsService.shouldSyncSteps].
  static bool shouldSyncSteps({
    required int steps,
    required String dateKey,
    required int? lastSyncedSteps,
    required String? lastSyncedDate,
  }) =>
      ReceiverStepsService.shouldSyncSteps(
        steps: steps,
        dateKey: dateKey,
        lastSyncedSteps: lastSyncedSteps,
        lastSyncedDate: lastSyncedDate,
      );

  late final ReceiverStepsService _stepsService =
      ReceiverStepsService(supabase: supabase);
  late final ReceiverSosCoordinator _sosCoordinator =
      ReceiverSosCoordinator(supabase: supabase);

  Future<void> _fetchTodaySteps() async {
    if (_isSyncingSteps || isClosed) return;
    final user = supabase.auth.currentUser;
    if (user == null) return;

    _isSyncingSteps = true;
    try {
      final now = DateTime.now();
      final midnight = DateTime(now.year, now.month, now.day);
      final dateKey = DateFormat('yyyy-MM-dd').format(midnight);

      // Hydrate last-synced snapshot from disk cache once so restarts skip unchanged writes.
      if (_lastSyncedStepDate == null) {
        final state = _stepsService.loadSyncState(user.id);
        _lastSyncedStepDate = state.date;
        _lastSyncedSteps = state.steps;
      }

      // Midnight rollover: flush yesterday's final step total once so steps walked
      // between the last evening tick and 23:59 are not lost.
      if (_lastSyncedStepDate != null && _lastSyncedStepDate != dateKey) {
        final prevWindow =
            ReceiverStepsService.buildPriorDayWindow(_lastSyncedStepDate);
        if (prevWindow != null) {
          try {
            final prevSteps = await _health.getTotalStepsInInterval(
              prevWindow.start,
              prevWindow.end,
            );
            if (prevSteps != null && prevSteps >= 0 && prevSteps != _lastSyncedSteps) {
              await _stepsService.upsertSteps(
                userId: user.id,
                dateKey: _lastSyncedStepDate!,
                steps: prevSteps,
              );
              debugPrint("🌙 Flushed final prior-day steps for $_lastSyncedStepDate: $prevSteps");
            }
          } catch (e) {
            debugPrint("⚠️ Prior-day step rollover flush failed: $e");
          }
        }
      }

      final rawSteps = await _health.getTotalStepsInInterval(midnight, now);
      if (rawSteps == null) {
        debugPrint("ℹ️ Health Connect returned null steps (no data source yet); skipping 0 overwrite");
        return;
      }
      final steps = rawSteps;
      debugPrint("🚶 Today's steps from Health API: $steps");

      if (!shouldSyncSteps(
        steps: steps,
        dateKey: dateKey,
        lastSyncedSteps: _lastSyncedSteps,
        lastSyncedDate: _lastSyncedStepDate,
      )) {
        debugPrint("ℹ️ Step count unchanged ($steps on $dateKey); skipping DB upsert");
        return;
      }

      await _stepsService.upsertSteps(
        userId: user.id,
        dateKey: dateKey,
        steps: steps,
      );

      _lastSyncedStepDate = dateKey;
      _lastSyncedSteps = steps;
      await _stepsService.saveSyncState(user.id, dateKey, steps);

      if (Get.isRegistered<ActivityController>()) {
        Get.find<ActivityController>().markActive(syncToServer: false);
      }

      debugPrint("🚶 Steps synced: $steps");
    } catch (e) {
      debugPrint("❌ Health step fetch error: $e");
    } finally {
      _isSyncingSteps = false;
    }
  }

  
  // SOS
  
  /// Formats the user-facing fallback message when SOS is tapped without an
  /// active authenticated session.
  @visibleForTesting
  static String unauthenticatedSosMessage([String? emergencyNumber]) {
    final number = emergencyNumber ?? AppConfig.emergencyNumber;
    return 'Please sign in again. For immediate emergencies, call $number directly.';
  }

  Future<void> _enqueueOfflineSos(String uid, Map<String, dynamic> entry) =>
      _sosCoordinator.enqueueOfflineSos(uid, entry);

  Future<void> flushPendingOfflineSos() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;
    final items = ReceiverSosCoordinator.pruneExpiredItems(
      _sosCoordinator.loadPendingOfflineSos(user.id),
      nowUtc: DateTime.now().toUtc(),
    );
    if (items.isEmpty) {
      await _sosCoordinator.savePendingOfflineSos(user.id, const []);
      return;
    }

    final remaining = <Map<String, dynamic>>[];
    for (final item in items) {
      try {
        final sosAlertId = await _insertSosRow(
          userId: user.id,
          lat: (item['lat'] as num?)?.toDouble(),
          lng: (item['lng'] as num?)?.toDouble(),
          message: item['message']?.toString() ?? 'Emergency SOS triggered (delayed sync)',
        ).timeout(_networkTimeout);
        final caregiverIds = await _getCaregiverIds().timeout(_networkTimeout);
        if (caregiverIds.isNotEmpty) {
          await _notifyAllCaregivers(
            caregiverIds: caregiverIds,
            title: item['title']?.toString() ?? 'EMERGENCY SOS',
            body: item['body']?.toString() ?? 'Delayed SOS alert synced after reconnect.',
            type: 'sos',
            extraData: {
              if (sosAlertId.isNotEmpty) 'sos_alert_id': sosAlertId,
              'has_location': ((item['lat'] != null && item['lng'] != null)).toString(),
              'delayed_sync': 'true',
            },
          );
        }
      } catch (_) {
        remaining.add(item);
      }
    }

    await _sosCoordinator.savePendingOfflineSos(user.id, remaining);
  }

  /// Inserts an SOS row using `null` when GPS is unavailable, falling back to
  /// `0.0` ONLY if the live DB rejects NULL with PostgreSQL 23502.
  Future<String> _insertSosRow({
    required String userId,
    required double? lat,
    required double? lng,
    required String message,
  }) =>
      _sosCoordinator.insertSosRow(
        userId: userId,
        lat: lat,
        lng: lng,
        message: message,
      );

  SnackBarAction _callEmergencyAction() {
    return SnackBarAction(
      label: 'CALL ${AppConfig.emergencyNumber}',
      textColor: Colors.white,
      onPressed: () {
        unawaited(
          launchUrl(Uri(scheme: 'tel', path: AppConfig.emergencyNumber))
              .catchError((_) => false),
        );
      },
    );
  }

  Future<void> sendSOS() async {
    final user = supabase.auth.currentUser;
    if (user == null) {
      const failTitle = 'SOS Unavailable';
      final failMsg = unauthenticatedSosMessage();
      UserErrorMessages.announce(Get.context, '$failTitle. $failMsg');
      AppSnackbar.show(
        failTitle,
        failMsg,
        backgroundColor: Colors.red.shade700,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 6),
      );
      return;
    }
    if (_isSendingSOS) {
      debugPrint("🚨 SOS already in progress, ignoring duplicate tap");
      return;
    }
    _isSendingSOS = true;
    isSendingSOS.value = true;

    if (kDebugMode) debugPrint("🚨 SEND SOS tapped by ${user.id}");

    bool hasLocation = false;
    bool usedLastKnown = false;
    double? lat;
    double? lng;
    String msg = 'Emergency SOS triggered';
    String alertTitle = 'EMERGENCY SOS';
    String alertBody = 'An SOS alert was triggered!';

    try {
      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: trackingConfig.sosLocationTimeout,
          ),
        );
      } catch (locErr) {
        debugPrint("⚠️ Fresh high-accuracy SOS fix timed out/failed ($locErr); trying last known fallback");
        try {
          position = await Geolocator.getLastKnownPosition();
          usedLastKnown = position != null;
        } catch (_) {}
      }

      hasLocation = position != null &&
          AdaptiveLocationPolicy.isValidLatLng(position.latitude, position.longitude);
      lat = hasLocation ? position.latitude : null;
      lng = hasLocation ? position.longitude : null;
      if (!hasLocation) {
        msg = 'Emergency SOS triggered (Location unavailable)';
      } else if (usedLastKnown) {
        final ageMins = DateTime.now().toUtc().difference(position.timestamp.toUtc()).inMinutes;
        if (ageMins > 5) {
          msg = 'Emergency SOS triggered (Last known location: ${ageMins}m old)';
        }
      }

      final senderName = userName.value.trim();
      final alertCopy = ReceiverSosCoordinator.buildAlertCopy(
        senderName: senderName,
        hasLocation: hasLocation,
        usedLastKnown: usedLastKnown,
      );
      alertTitle = alertCopy.title;
      alertBody = alertCopy.body;

      if (kDebugMode) debugPrint("📍 SOS location valid=$hasLocation cached=$usedLastKnown");

      final sosAlertId = await _insertSosRow(
        userId: user.id,
        lat: lat,
        lng: lng,
        message: msg,
      ).timeout(_networkTimeout);

      // Notify ALL linked caregivers and inspect truthful delivery outcome.
      int linkedCount = 0;
      int deliveredCount = 0;
      try {
        final caregiverIds = await _getCaregiverIds().timeout(_networkTimeout);
        linkedCount = caregiverIds.length;
        if (caregiverIds.isNotEmpty) {
          final batch = await _notifyAllCaregiversBatch(
            caregiverIds: caregiverIds,
            title: alertTitle,
            body: alertBody,
            type: "sos",
            extraData: {
              if (sosAlertId.isNotEmpty) 'sos_alert_id': sosAlertId,
              if (senderName.isNotEmpty) 'receiver_name': senderName,
              'has_location': hasLocation.toString(),
            },
          );
          deliveredCount = batch.sentCount;
        }
      } catch (fcmErr) {
        debugPrint("⚠️ SOS saved to DB, but push notification failed: $fcmErr");
      }

      if (Get.isRegistered<ActivityController>()) {
        Get.find<ActivityController>().markActive(syncToServer: false);
      }

      if (linkedCount > 0 && deliveredCount == linkedCount) {
        final sosMessage = hasLocation
            ? "Alert sent to $deliveredCount caregiver(s). For immediate emergencies, call ${AppConfig.emergencyNumber}."
            : "Alert sent (GPS unavailable). For immediate emergencies, call ${AppConfig.emergencyNumber}.";
        UserErrorMessages.announce(Get.context, 'SOS Sent. $sosMessage');
        AppSnackbar.show(
          "SOS Sent",
          sosMessage,
          backgroundColor: Colors.red.shade600,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          duration: const Duration(seconds: 5),
        );
      } else if (deliveredCount > 0 && deliveredCount < linkedCount) {
        final partialMsg =
            "Saved & sent to $deliveredCount of $linkedCount caregivers. Call ${AppConfig.emergencyNumber} for immediate help.";
        UserErrorMessages.announce(Get.context, 'SOS Partially Sent. $partialMsg');
        AppSnackbar.show(
          "SOS Partially Sent",
          partialMsg,
          backgroundColor: Colors.orange.shade800,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          duration: const Duration(seconds: 7),
          action: _callEmergencyAction(),
        );
      } else {
        final notDeliveredMsg = linkedCount == 0
            ? "No linked caregiver found. Call ${AppConfig.emergencyNumber} directly for help."
            : "Saved to server, but push notification could not be delivered. Call ${AppConfig.emergencyNumber} directly.";
        UserErrorMessages.announce(
          Get.context,
          'SOS Saved — Push Not Delivered. $notDeliveredMsg',
        );
        AppSnackbar.show(
          "SOS Saved — Push Not Delivered",
          notDeliveredMsg,
          backgroundColor: Colors.red.shade800,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          duration: const Duration(seconds: 8),
          action: _callEmergencyAction(),
        );
      }
    } catch (e) {
      debugPrint("❌ SOS INSERT FAILED: ${e.runtimeType}");
      await _enqueueOfflineSos(user.id, {
        'lat': lat,
        'lng': lng,
        'message': msg,
        'title': alertTitle,
        'body': alertBody,
        'queued_at': DateTime.now().toUtc().toIso8601String(),
      });
      final failMsg =
          "Offline — SOS queued for retry. Call ${AppConfig.emergencyNumber} / emergency services now.";
      UserErrorMessages.announce(Get.context, 'Offline — SOS Queued. $failMsg');
      AppSnackbar.show(
        "Offline — SOS Queued. Call ${AppConfig.emergencyNumber} Now",
        failMsg,
        backgroundColor: Colors.red.shade900,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 10),
        action: _callEmergencyAction(),
      );
    } finally {
      _isSendingSOS = false;
      if (!isClosed) {
        isSendingSOS.value = false;
      }
    }
  }

// MOOD DIALOG CONTROL (2-HOUR LOGIC)

  final shouldShowMoodDialog = false.obs;
  final isSubmittingMood = false.obs;
  DateTime? _lastMoodSubmissionTime;
  Future<void> checkTodayMood() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    final nowLocal = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(nowLocal);

    // Fetch the most recent mood entry (not just today's local date) so the
    // 2-hour cooldown cannot be bypassed right after midnight (MOOD-01).
    final res = await supabase
        .from('mood_tracking')
        .select('mood, mood_date, updated_at')
        .eq('user_id', user.id)
        .order('updated_at', ascending: false)
        .limit(1)
        .maybeSingle()
        .timeout(_networkTimeout);

    if (res != null && res['mood'] != null) {
      final parsedUpdated =
          AdaptiveLocationPolicy.parseServerTimestampToLocal(
        res['updated_at']?.toString(),
      );
      final isToday = res['mood_date']?.toString() == today;
      if (isToday) {
        selectedMood.value = res['mood'].toString();
        moodSubmittedToday.value = true;
      } else {
        moodSubmittedToday.value = false;
      }

      if (parsedUpdated != null) {
        _lastMoodSubmissionTime = parsedUpdated;
        final diff = nowLocal.difference(parsedUpdated);
        // If clock jumped backwards (negative diff), still allow prompt only after new day.
        shouldShowMoodDialog.value =
            diff.isNegative ? !isToday : diff.inMinutes >= 120;
        debugPrint(
            "🙂 Mood exists (isToday=$isToday) | Last updated ${diff.inMinutes} mins ago");
      } else {
        shouldShowMoodDialog.value = !isToday;
      }
    } else {
      moodSubmittedToday.value = false;
      shouldShowMoodDialog.value = true; // First time
      debugPrint("🙂 No mood yet → dialog allowed");
    }
  }


  Future<void> submitMood(String mood) async {
    if (isSubmittingMood.value) return;
    final user = supabase.auth.currentUser;
    if (user == null) return;

    // Snapshot state so optimistic UI rolls back completely on failure (MOOD-01).
    final prevMood = selectedMood.value;
    final prevSubmitted = moodSubmittedToday.value;
    final prevShowDialog = shouldShowMoodDialog.value;
    final prevSubmissionTime = _lastMoodSubmissionTime;

    isSubmittingMood.value = true;
    try {
      final now = DateTime.now();
      final today = DateFormat('yyyy-MM-dd').format(now);

      selectedMood.value = mood;
      moodSubmittedToday.value = true;
      shouldShowMoodDialog.value = false;
      _lastMoodSubmissionTime = now;

      await supabase.from('mood_tracking').upsert(
        {
          'user_id': user.id,
          'mood': mood,
          'mood_date': today,
          'updated_at': now.toUtc().toIso8601String(),
        },
        onConflict: 'user_id,mood_date',
      ).timeout(_networkTimeout);

      // Notify ALL linked caregivers without failing mood submission if FCM fails
      try {
        final caregiverIds = await _getCaregiverIds();
        if (caregiverIds.isNotEmpty) {
          await _notifyAllCaregivers(
            caregiverIds: caregiverIds,
            title: "Mood Update",
            body: "Receiver is feeling $mood",
            type: "mood_update",
          );
        }
      } catch (fcmErr) {
        debugPrint("⚠️ Mood FCM notification failed: $fcmErr");
      }

      debugPrint("🙂 Mood updated → $mood");
    } catch (e) {
      selectedMood.value = prevMood;
      moodSubmittedToday.value = prevSubmitted;
      shouldShowMoodDialog.value = prevShowDialog;
      _lastMoodSubmissionTime = prevSubmissionTime;
      debugPrint("❌ Mood submit failed (rolled back): $e");
      AppSnackbar.show(
        "Could Not Save Mood",
        "Please check your connection and try again.",
        snackPosition: SnackPosition.BOTTOM,
      );
    } finally {
      isSubmittingMood.value = false;
    }
  }

  Future<void> refreshDashboard() async {
    if (isLoading.value || _isRefreshing) return;

    try {
      _isRefreshing = true;
      _cachedGeofence = null;
      _geofenceCachedAt = null;

      final user = supabase.auth.currentUser;
      if (user == null) return;

      await Future.wait([
        _runGuarded('syncDeviceStatus', syncDeviceStatus),
        _runGuarded('refreshDeviceConnectionStatus', refreshDeviceConnectionStatus),
        _runGuarded('checkTodayMood', checkTodayMood),
        _runGuarded(
          'loadTasks',
          () => taskController.loadTasksForReceiver(user.id),
        ),
        _runGuarded(
          'loadEvents',
          () => Get.find<EventsController>().loadEventsForReceiver(user.id),
        ),
      ]);

      if (!isClosed) {
        unawaited(startAutomaticLocationSharing());
        unawaited(startStepTracking());
        unawaited(onAppResumed());
      }
    } finally {
      _isRefreshing = false;
    }
  }

  Future<void> syncFcmToken() async {
    await NotificationService.syncFcmToken();
  }

  /// Returns ALL linked caregiver IDs for the current receiver (never uses
  /// `.maybeSingle()` so multi-caregiver accounts never drop alerts with PGRST116).
  /// Cached in memory with a 5-minute TTL (invalidated on link/unlink/resume/logout).
  // TODO: add `.eq('status', 'active')` once confirmed by live schema SQL check.
  Future<List<String>> _getCaregiverIds({bool forceRefresh = false}) async {
    final uid = supabase.auth.currentUser?.id;
    if (uid == null) return const [];
    final now = DateTime.now();
    if (!forceRefresh &&
        isCaregiverIdsCacheValid(cachedAt: _caregiverIdsCachedAt, now: now)) {
      return _cachedCaregiverIds;
    }
    final rows = await supabase
        .from('care_links')
        .select('caregiver_id')
        .eq('receiver_id', uid)
        .timeout(_networkTimeout);
    final ids = <String>[];
    for (final row in rows) {
      final cid = row['caregiver_id']?.toString();
      if (cid != null && cid.isNotEmpty && !ids.contains(cid)) {
        ids.add(cid);
      }
    }
    _cachedCaregiverIds = ids;
    _cachedCaregiverId = ids.isNotEmpty ? ids.first : null;
    _caregiverIdsCachedAt = now;
    return ids;
  }

  Future<String?> _getCaregiverId() async {
    final ids = await _getCaregiverIds();
    return ids.isNotEmpty ? ids.first : null;
  }

  /// Fans out via batched `send-fcm` (single call with legacy fallback) and
  /// returns full delivery counts so SOS/alerts can report truthful status.
  Future<FcmBatchResult> _notifyAllCaregiversBatch({
    required List<String> caregiverIds,
    required String title,
    required String body,
    required String type,
    Map<String, String>? extraData,
  }) {
    return FcmService.sendBatchNotification(
      receiverIds: caregiverIds,
      title: title,
      body: body,
      type: type,
      extraData: extraData,
    );
  }

  /// Fans out an FCM notification to every linked caregiver with per-recipient
  /// error isolation. Returns `true` when every send succeeded.
  Future<bool> _notifyAllCaregivers({
    required List<String> caregiverIds,
    required String title,
    required String body,
    required String type,
    Map<String, String>? extraData,
  }) async {
    if (caregiverIds.isEmpty) return false;
    final res = await _notifyAllCaregiversBatch(
      caregiverIds: caregiverIds,
      title: title,
      body: body,
      type: type,
      extraData: extraData,
    );
    return res.allDelivered;
  }

  Future<void> refreshQuickData() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    try {
      debugPrint("🔄 Receiver quick refresh");

      await Future.wait([
        syncDeviceStatus(),
        refreshDeviceConnectionStatus(),
        checkTodayMood(),
        Get.find<TaskController>().loadTasksForReceiver(user.id),
        Get.find<EventsController>().loadEventsForReceiver(user.id),
      ]);

    } catch (e) {
      debugPrint("❌ Receiver refresh error: $e");
    }
  }

}
