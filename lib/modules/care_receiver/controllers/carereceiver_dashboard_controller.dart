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

import '../../../app/utils/constants.dart';
import '../../../core/models/task_model.dart';
import '../../../core/repositories/task_repository.dart';
import '../../../core/repositories/user_repository.dart';
import '../../../core/services/adaptive_location_policy.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/fcm_service.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../../core/services/native_geofence_service.dart';
import '../../../core/services/notification_service.dart';
import '../../events/controllers/events_controller.dart';
import '../../events/widgets/healthconnect_dialog.dart';
import '../../tasks/controllers/task_controller.dart';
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
  bool _hasExitedSafeZone = false;
  bool _nativeGeofenceRegisteredWithBg = false;
  bool _promptedBackgroundPermission = false;
  String? _cachedCaregiverId;
  StreamSubscription<AuthState>? _authStateSub;
  final isSharingLocation = false.obs;
  final locationStatusMessage = "Initializing...".obs;

  bool _isAppInForeground = true;
  TrackingMode _trackingMode = TrackingMode.moving;
  int _stationaryStreak = 0;
  final AdaptiveTrackingConfig trackingConfig = AdaptiveLocationPolicy.defaultConfig;
  RealtimeChannel? _trackingChannel;
  DateTime? _lastDbLocationSync;
  DateTime? _nextDbRetryAllowedAt;
  double? _lastDbLatitude;
  double? _lastDbLongitude;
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
        _cachedCaregiverId = null;
        return;
      }
      unawaited(_syncNativeAuthContext(caregiverId: _cachedCaregiverId));
    });
  }

  Future<void> onAppResumed() async {
    if (isClosed) return;
    _isAppInForeground = true;
    await _syncNativeAuthContext();
    await _flushPendingGeofenceEvents();
    await reconcilePendingTakenAlarms();
    await _syncNativeGeofenceFromCacheOrServer();
    if (_locationStarted) {
      _scheduleNextLocationTick();
      unawaited(_sendLocationOnce());
    }
    if (_stepsStarted) {
      _startStepSyncTimer();
      unawaited(_fetchTodaySteps());
    }
  }

  Future<void> onAppBackgrounded() async {
    _isAppInForeground = false;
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
      supabaseUrl: constants.supabaseUrl,
      supabaseAnonKey: constants.supabaseKey,
      userId: user.id,
      accessToken: session.accessToken,
      refreshToken: session.refreshToken,
      tokenExpiresAtMs: expiresAtMs,
      caregiverId: resolvedCaregiverId,
    );
  }

  Future<void> reconcilePendingTakenAlarms() async {
    if (_isReconcilingTakenAlarms || isClosed) return;
    _isReconcilingTakenAlarms = true;

    try {
      final user = supabase.auth.currentUser;
      if (user == null) return;

      final pendingIds = await NativeAlarmService.getPendingTakenAlarmIds();
      if (pendingIds.isEmpty) return;

      debugPrint(
        "🔄 Reconciling ${pendingIds.length} pending TAKEN alarm acknowledgement(s)",
      );

      final taskRepo = Get.isRegistered<TaskRepository>()
          ? Get.find<TaskRepository>()
          : TaskRepository(supabase: supabase);

      final nowIso = DateTime.now().toUtc().toIso8601String();
      final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final confirmedIds = <String>[];
      bool anyTaskUpdated = false;

      // Load tasks once (force remote so completed_dates stays authoritative).
      List<TaskModel> tasks = const [];
      bool tasksLoadedRemotely = false;
      try {
        tasks = await taskRepo
            .getTasks(user.id, forceRemote: true)
            .timeout(_networkTimeout);
        tasksLoadedRemotely = true;
      } catch (e) {
        debugPrint("⚠️ Failed loading tasks during alarm ack reconciliation: $e");
      }

      for (final rawAlarmId in pendingIds) {
        final alarmId = rawAlarmId.trim();
        if (alarmId.isEmpty) {
          confirmedIds.add(rawAlarmId);
          continue;
        }

        final normalizedId = alarmId.startsWith('snooze_')
            ? alarmId.substring('snooze_'.length)
            : alarmId;

        bool alarmAckError = false;
        bool alarmAckSucceeded = false;

        try {
          await supabase
              .from('alarm_instances')
              .update({
                'status': 'acknowledged',
                'acknowledged_at': nowIso,
              })
              .eq('id', normalizedId)
              .timeout(_networkTimeout);
          alarmAckSucceeded = true;
        } on PostgrestException catch (e) {
          // 22P02 occurs when alarm_instances.id is UUID while the native alarm ID
          // is a numeric task ID or `event_<id>`. Do not treat schema mismatch as a
          // transient failure that blocks task completion clearing.
          if (e.code != '22P02') {
            alarmAckError = true;
            debugPrint(
              "⚠️ alarm_instances ack failed for $alarmId (${e.code}): ${e.message}",
            );
          }
        } catch (e) {
          alarmAckError = true;
          debugPrint("⚠️ alarm_instances ack failed for $alarmId: $e");
        }

        final taskId = int.tryParse(normalizedId);
        if (taskId != null) {
          if (!tasksLoadedRemotely) {
            // Cannot confirm task completion without reaching Supabase; retry later.
            continue;
          }

          TaskModel? matchingTask;
          for (final t in tasks) {
            if (t.id == taskId) {
              matchingTask = t;
              break;
            }
          }

          if (matchingTask != null) {
            final updatedDates = List<String>.from(matchingTask.completedDates);
            final alreadyMarkedToday = updatedDates.contains(todayKey);
            if (!alreadyMarkedToday) {
              updatedDates.add(todayKey);
            }
            final updatedTask = matchingTask.copyWith(
              isCompleted: matchingTask.repeatType == 'none'
                  ? true
                  : matchingTask.isCompleted,
              completedDates: updatedDates,
            );

            final saved = await taskRepo
                .updateTask(taskId, updatedTask)
                .timeout(_networkTimeout);

            if (saved != null && !alarmAckError) {
              confirmedIds.add(rawAlarmId);
              anyTaskUpdated = true;
              debugPrint("✅ Reconciled TAKEN alarm for task #$taskId ($todayKey)");
            } else {
              debugPrint(
                "⚠️ Leaving pending alarm $alarmId queued (saved=${saved != null}, ackErr=$alarmAckError)",
              );
            }
          } else if (!alarmAckError) {
            // Task no longer exists on server and alarm_instances had no transient error.
            confirmedIds.add(rawAlarmId);
          }
        } else {
          // Non-numeric ID (e.g., UUID alarm_instance or event_<id>).
          if (alarmAckSucceeded || (!alarmAckError && normalizedId.startsWith('event_'))) {
            confirmedIds.add(rawAlarmId);
          }
        }
      }

      if (confirmedIds.isNotEmpty) {
        await NativeAlarmService.clearPendingTakenAlarmIds(confirmedIds);
        debugPrint("🧹 Cleared ${confirmedIds.length} reconciled alarm ID(s)");
      }

      if (anyTaskUpdated && Get.isRegistered<TaskController>() && !isClosed) {
        unawaited(taskController.loadTasksForReceiver(user.id));
      }
    } catch (e) {
      debugPrint("⚠️ reconcilePendingTakenAlarms error: $e");
    } finally {
      _isReconcilingTakenAlarms = false;
    }
  }

  Future<void> _flushPendingGeofenceEvents() async {
    if (!NativeGeofenceService.isSupported) return;
    final pending = await NativeGeofenceService.consumePendingEvents();
    if (pending.isEmpty) return;

    debugPrint("🔄 Flushing ${pending.length} queued native geofence event(s)");
    final user = supabase.auth.currentUser;
    if (user == null) return;

    final caregiverId = _cachedCaregiverId ?? await _getCaregiverId();
    _cachedCaregiverId = caregiverId;

    for (final event in pending) {
      final lat = (event['latitude'] as num?)?.toDouble();
      final lng = (event['longitude'] as num?)?.toDouble();
      final ts = event['timestamp']?.toString() ?? DateTime.now().toUtc().toIso8601String();
      final transition = event['transition']?.toString() ?? '';
      final isOutside = event['is_outside'] == true;
      final shouldAlert = event['should_alert'] == true;
      final geofenceId = event['geofence_id']?.toString() ?? '';

      if (lat != null && lng != null && !(lat == 0.0 && lng == 0.0)) {
        try {
          await supabase.from('user_locations').upsert(
            {
              'user_id': user.id,
              'latitude': lat,
              'longitude': lng,
              'last_activity_at': ts,
              'updated_at': ts,
            },
            onConflict: 'user_id',
          );
        } catch (e) {
          debugPrint("⚠️ Failed flushing queued geofence location: $e");
        }
      }

      if (shouldAlert && caregiverId != null && caregiverId.isNotEmpty) {
        final title = transition == 'EXIT' ? 'Safe Zone Alert!' : 'Safe Zone Update';
        final body = transition == 'EXIT'
            ? 'The receiver has left the safe zone.'
            : 'The receiver has returned to the safe zone.';
        await FcmService.sendNotification(
          receiverId: caregiverId,
          title: title,
          body: body,
          type: 'location_alert',
          extraData: {
            'transition': transition,
            'is_outside': isOutside.toString(),
            if (geofenceId.isNotEmpty) 'geofence_id': geofenceId,
          },
        );
      }
    }
  }

  Future<void> _syncNativeGeofenceFromCacheOrServer() async {
    if (!NativeGeofenceService.isSupported) return;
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
        try {
          await CacheService.instance.set(cacheKey, {'empty': true});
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

    if (result.needsBackgroundPermission && !_promptedBackgroundPermission && !isClosed) {
      _promptedBackgroundPermission = true;
      _maybePromptBackgroundLocationRationale();
    }
  }

  void _maybePromptBackgroundLocationRationale() {
    if (Get.isDialogOpen == true || Get.context == null) return;
    Get.dialog(
      AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text('Background Safe Zone Access'),
        content: const Text(
          'To keep Safe Zone alerts working even when ElderCare is closed or the screen is locked, please allow location access "All the time" in Settings.',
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
            child: const Text('Allow'),
          ),
        ],
      ),
    );
  }

  Future<void> _notifyCaregiverAppOpened() async {
    try {
      final caregiverId = await _getCaregiverId().timeout(_networkTimeout);
      if (caregiverId != null) {
        await FcmService.sendNotification(
          receiverId: caregiverId,
          title: "Receiver Online",
          body: "The care receiver has just opened the app.",
          type: "app_opened",
        );
      }
    } catch (e) {
      debugPrint("⚠️ Failed to notify caregiver on app open: $e");
    }
  }

  @override
  void onClose() {
    debugPrint("🧹 ReceiverDashboardController disposed");
    NativeGeofenceService.setTransitionListener(null);
    _authStateSub?.cancel();
    flushLocationToDatabase();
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
      unawaited(startAutomaticLocationSharing());
      unawaited(startStepTracking());
    }
  }
  
  // DEVICE STATUS
  
  Future<void> syncDeviceStatus() async {
    if (lastDeviceSync != null &&
        DateTime.now().difference(lastDeviceSync!).inMinutes < 5) {
      return;
    }

    lastDeviceSync = DateTime.now();

    final user = supabase.auth.currentUser;
    if (user == null) return;

    final level = await _battery.batteryLevel;
    final chargingState = await _battery.batteryState;

    batteryLevel.value = level;
    isCharging.value = chargingState == BatteryState.charging;

    await supabase.from('device_status').upsert(
      {
        'user_id': user.id,
        'battery_level': level,
        'charging': isCharging.value,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      onConflict: 'user_id',
    );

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
        .maybeSingle();

    if (res == null) {
      isDeviceConnected.value = false;
      debugPrint("📡 Device offline");
      return;
    }

    final last = DateTime.parse(res['updated_at']).toLocal();
    isDeviceConnected.value =
        DateTime.now().difference(last).inMinutes <= 10;

    debugPrint("📡 Device connected: ${isDeviceConnected.value}");
  }

  
  // LOCATION SHARING (LOGGED)
  
  Future<void> startAutomaticLocationSharing() async {
    if (_locationStarted || _isStartingLocation || isClosed) return;
    _isStartingLocation = true;

    try {
      debugPrint("📍 Starting location sharing");

      final user = supabase.auth.currentUser;
      if (user == null) return;

      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        locationStatusMessage.value = "Enable GPS";
        if (!_promptedLocationSettings) {
          _promptedLocationSettings = true;
          await Geolocator.openLocationSettings();
          serviceEnabled = await Geolocator.isLocationServiceEnabled();
        }
        if (!serviceEnabled) {
          debugPrint("❌ Location still disabled");
          return;
        }
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        locationStatusMessage.value = "Permission denied";
        debugPrint("❌ Location permission denied");
        return;
      }

      if (isClosed) return;

      debugPrint("✅ Location permission granted: $permission");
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
      final nowIso = now.toUtc().toIso8601String();
      await supabase.from('user_locations').upsert(
        {
          'user_id': userId,
          'latitude': lat,
          'longitude': lng,
          'last_activity_at': nowIso,
          'updated_at': nowIso,
        },
        onConflict: 'user_id',
      );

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
      debugPrint("💾 Location synced to Postgres (flush=$isLifecycleFlush)");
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
    if (user == null) return;
    if (_lastLatitude != null && _lastLongitude != null) {
      await _syncLocationToPostgres(
        user.id,
        _lastLatitude!,
        _lastLongitude!,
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
      try {
        position = await Geolocator.getCurrentPosition(
          locationSettings: LocationSettings(
            accuracy: accuracy,
            timeLimit: _locationTimeout,
          ),
        );
      } catch (e) {
        debugPrint("⚠️ getCurrentPosition (${accuracy.name}) timed out/failed ($e); trying last known position");
        try {
          position = await Geolocator.getLastKnownPosition();
        } catch (lastErr) {
          debugPrint("⚠️ getLastKnownPosition failed: $lastErr");
        }
      }

      if (position == null ||
          !AdaptiveLocationPolicy.isValidLatLng(position.latitude, position.longitude)) {
        locationStatusMessage.value = "Waiting for GPS...";
        debugPrint("⚠️ No valid location fix available for this tick");
        return;
      }

      // Evaluate movement-aware adaptive mode before scheduling the next tick.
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

      locationStatusMessage.value = "Sharing location";
      _lastLatitude = position.latitude;
      _lastLongitude = position.longitude;
      _locationDirty = true;

      debugPrint(
        "📍 Broadcasting live location (${_trackingMode.name}, "
        "moved=${evaluation.displacementMeters?.round() ?? 0}m) → "
        "lat: ${position.latitude}, lng: ${position.longitude}",
      );

      final nowIso = DateTime.now().toUtc().toIso8601String();

      // 1. WebSocket Broadcast to Caregiver (0% DB CPU)
      try {
        _initTrackingChannel(user.id);
        await _trackingChannel?.sendBroadcastMessage(
          event: 'location_update',
          payload: {
            'latitude': position.latitude,
            'longitude': position.longitude,
            'updated_at': nowIso,
          },
        );
        debugPrint("📡 Broadcasted live location via WebSocket");
      } catch (e) {
        debugPrint("⚠️ Realtime broadcast error: $e");
      }

      // 2. Mark local activity without network write
      if (Get.isRegistered<ActivityController>()) {
        Get.find<ActivityController>().markActive(syncToServer: false);
      }

      // 3. Throttled, dirty-checked, distance-filtered Postgres backup write
      await _syncLocationToPostgres(user.id, position.latitude, position.longitude);

      // 4. Foreground geofence evaluation (native handles background alerts)
      await _checkSafeZone(position.latitude, position.longitude);

      debugPrint("📍 Location tick completed (next=${AdaptiveLocationPolicy.intervalForMode(_trackingMode, config: trackingConfig).inSeconds}s)");
    } catch (e) {
      debugPrint("⚠️ Location tick error: $e");
    } finally {
      _isSendingLocation = false;
      _scheduleNextLocationTick();
    }
  }

  Future<void> _checkSafeZone(double lat, double lng) async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    try {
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
          // Cache negative result with TTL to avoid repeated queries when no geofence exists
          _cachedGeofence = {'empty': true};
          _geofenceCachedAt = DateTime.now();
          _nativeGeofenceRegisteredWithBg = false;
          try {
            await CacheService.instance.set(cacheKey, {'empty': true});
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

      // Escalate tracking mode in real time on Safe Zone breach/return.
      final double sLat = (_cachedGeofence!['latitude'] as num).toDouble();
      final double sLng = (_cachedGeofence!['longitude'] as num).toDouble();
      final int radius = (_cachedGeofence!['radius'] as num).toInt();
      final distance = Geolocator.distanceBetween(lat, lng, sLat, sLng);
      final nowOutside = distance > radius;

      if (nowOutside) {
        _setTrackingMode(TrackingMode.breach);
      } else if (_hasExitedSafeZone) {
        _stationaryStreak = 0;
        _setTrackingMode(TrackingMode.moving);
      }

      // When native Android GeofencingClient is active with background permission,
      // avoid sending duplicate exit alerts from the foreground Dart timer.
      if (_nativeGeofenceRegisteredWithBg) {
        _hasExitedSafeZone = nowOutside;
        return;
      }

      if (nowOutside) {
        if (!_hasExitedSafeZone) {
          _hasExitedSafeZone = true;
          final caregiverId = await _getCaregiverId();
          if (caregiverId != null) {
            await FcmService.sendNotification(
              receiverId: caregiverId,
              title: "Safe Zone Alert!",
              body: "The receiver has left the safe zone.",
              type: "location_alert"
            );
          }
        }
      } else {
        _hasExitedSafeZone = false;
      }
    } catch (e) {
      debugPrint("Geofence check error: $e");
    }
  }

  
  // STEPS

  final Health _health = Health();

  Future<void> startStepTracking() async {
    if (_stepsStarted || _isStartingSteps || isClosed) return;
    _isStartingSteps = true;

    final user = supabase.auth.currentUser;
    if (user == null) {
      _isStartingSteps = false;
      return;
    }

    try {
      // Request permission for reading step data
      final types = [HealthDataType.STEPS];

      bool requested = await _health.requestAuthorization(types);

      if (!requested) {
        debugPrint("❌ Health permission denied");
        return;
      }

      if (isClosed) return;

      _stepsStarted = true;
      debugPrint("✅ Health permission granted");

      // fetch steps immediately
      await _fetchTodaySteps();

      // refresh periodically while foregrounded (20 min interval; unchanged counts skipped)
      _startStepSyncTimer();

      debugPrint("🚶 Health step tracking started");
    } catch (e) {
      debugPrint("❌ Health step tracking error: $e");

      if (!_healthDialogShown &&
          e.toString().contains("Health Connect is not available")) {
        _healthDialogShown = true;
        showHealthConnectDialog();
      }
    } finally {
      _isStartingSteps = false;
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
  static bool shouldSyncSteps({
    required int steps,
    required String dateKey,
    required int? lastSyncedSteps,
    required String? lastSyncedDate,
  }) {
    if (steps < 0) return false;
    if (lastSyncedDate == dateKey && lastSyncedSteps == steps) return false;
    return true;
  }

  Future<void> _fetchTodaySteps() async {
    if (_isSyncingSteps || isClosed) return;
    final user = supabase.auth.currentUser;
    if (user == null) return;

    _isSyncingSteps = true;
    try {
      final now = DateTime.now();
      final midnight = DateTime(now.year, now.month, now.day);
      final dateKey = midnight.toIso8601String().substring(0, 10);

      // Hydrate last-synced snapshot from disk cache once so restarts skip unchanged writes.
      final cacheKey = CacheService.userKey(user.id, 'steps_sync_state');
      if (_lastSyncedStepDate == null) {
        try {
          final cached = CacheService.instance.get<Map<String, dynamic>>(
            cacheKey,
            fromJson: (j) => Map<String, dynamic>.from(j as Map),
          );
          if (cached != null) {
            _lastSyncedStepDate = cached.data['date']?.toString();
            _lastSyncedSteps = (cached.data['steps'] as num?)?.toInt();
          }
        } catch (_) {}
      }

      final steps = await _health.getTotalStepsInInterval(midnight, now) ?? 0;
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

      await supabase.from('steps_data').upsert(
        {
          'user_id': user.id,
          'date': dateKey,
          'steps': steps,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        onConflict: 'user_id,date',
      );

      _lastSyncedStepDate = dateKey;
      _lastSyncedSteps = steps;
      try {
        await CacheService.instance.set(cacheKey, {
          'date': dateKey,
          'steps': steps,
        });
      } catch (_) {}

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
  
  Future<void> sendSOS() async {
    final user = supabase.auth.currentUser;
    if (user == null) return;
    if (_isSendingSOS) {
      debugPrint("🚨 SOS already in progress, ignoring duplicate tap");
      return;
    }
    _isSendingSOS = true;
    isSendingSOS.value = true;

    if (kDebugMode) debugPrint("🚨 SEND SOS tapped by ${user.id}");

    try {
      // Always request a FRESH high-accuracy GPS fix first for SOS (never stale cache first).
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
        } catch (_) {}
      }

      final hasLocation = position != null &&
          AdaptiveLocationPolicy.isValidLatLng(position.latitude, position.longitude);
      final double lat = hasLocation ? position.latitude : 0.0;
      final double lng = hasLocation ? position.longitude : 0.0;
      final String msg = hasLocation
          ? 'Emergency SOS triggered'
          : 'Emergency SOS triggered (Location unavailable)';

      if (kDebugMode) debugPrint("📍 SOS location: $lat, $lng (valid=$hasLocation)");

      await supabase.from('sos_alerts').insert({
        'user_id': user.id,
        'lat': lat,
        'lng': lng,
        'message': msg,
        'handled': false,
      });

      // Notify caregiver separately so FCM failure doesn't falsely report DB insert failure.
      try {
        final caregiverId = await _getCaregiverId();
        if (caregiverId != null && caregiverId.isNotEmpty) {
          await FcmService.sendNotification(
            receiverId: caregiverId,
            title: "EMERGENCY SOS",
            body: hasLocation
                ? "Receiver has triggered an SOS alert!"
                : "Receiver triggered an SOS alert (location unavailable).",
            type: "sos",
          );
        }
      } catch (fcmErr) {
        debugPrint("⚠️ SOS saved to DB, but push notification failed: $fcmErr");
      }

      if (Get.isRegistered<ActivityController>()) {
        Get.find<ActivityController>().markActive(syncToServer: false);
      }

      Get.snackbar(
        "SOS Sent",
        hasLocation
            ? "Caregiver has been notified with your location"
            : "Caregiver alerted (GPS unavailable)",
        backgroundColor: Colors.red.shade600,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 3),
      );
    } catch (e) {
      debugPrint("❌ SOS INSERT FAILED: $e");
      Get.snackbar(
        "SOS Failed",
        "Could not send alert. Please call emergency services directly.",
        backgroundColor: Colors.red.shade700,
        colorText: Colors.white,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 5),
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

    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());

    final res = await supabase
        .from('mood_tracking')
        .select('mood, updated_at')
        .eq('user_id', user.id)
        .eq('mood_date', today)
        .maybeSingle();

    if (res != null) {
      selectedMood.value = res['mood'];
      moodSubmittedToday.value = true;

      _lastMoodSubmissionTime =
          DateTime.parse(res['updated_at']).toLocal();

      final diff =
      DateTime.now().difference(_lastMoodSubmissionTime!);

      //  Only show dialog if 2+ hours passed
      shouldShowMoodDialog.value = diff.inHours >= 2;

      debugPrint(
          "🙂 Mood exists | Last updated ${diff.inMinutes} mins ago");
    } else {
      moodSubmittedToday.value = false;
      shouldShowMoodDialog.value = true; // First time today
      debugPrint("🙂 No mood yet today → dialog allowed");
    }
  }


  Future<void> submitMood(String mood) async {
    if (isSubmittingMood.value) return;
    final user = supabase.auth.currentUser;
    if (user == null) return;

    isSubmittingMood.value = true;
    try {
      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());

      selectedMood.value = mood;
      moodSubmittedToday.value = true;
      shouldShowMoodDialog.value = false;
      _lastMoodSubmissionTime = DateTime.now();

      await supabase.from('mood_tracking').upsert(
        {
          'user_id': user.id,
          'mood': mood,
          'mood_date': today,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        onConflict: 'user_id,mood_date',
      );

      // Notify Caregiver without failing mood submission if FCM fails
      try {
        final caregiverId = await _getCaregiverId();
        if (caregiverId != null) {
          await FcmService.sendNotification(
            receiverId: caregiverId,
            title: "Mood Update",
            body: "Receiver is feeling $mood",
            type: "mood_update",
          );
        }
      } catch (fcmErr) {
        debugPrint("⚠️ Mood FCM notification failed: $fcmErr");
      }

      if (Get.isDialogOpen == true) {
        Get.back();
      }
      debugPrint("🙂 Mood updated → $mood");
    } catch (e) {
      debugPrint("❌ Mood submit failed: $e");
      Get.snackbar(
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

  Future<String?> _getCaregiverId() async {
    final uid = supabase.auth.currentUser?.id;
    if (uid == null) return null;
    final res = await supabase.from('care_links').select('caregiver_id').eq('receiver_id', uid).maybeSingle();
    return res?['caregiver_id'];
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
