import 'dart:async';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/config/app_config.dart';
import '../../../core/models/user_model.dart';
import '../../../core/repositories/user_repository.dart';
import '../../../core/services/adaptive_location_policy.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/emergency_alert_service.dart';
import '../../../core/services/location_realtime_manager.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../../core/services/native_geofence_service.dart';
import '../../../core/services/notification_service.dart';
import '../../dashboard/controllers/nav_controller.dart';
import '../../tasks/controllers/task_controller.dart';

class CaregiverDashboardController extends GetxController {

  TaskController get taskController => Get.find<TaskController>();
  final supabase = Supabase.instance.client;
  // ----------------------------- VITAL HISTORY FOR CHARTS -----------------------------
  RxList<double> heartRateHistory = <double>[].obs;
  RxList<double> oxygenHistory = <double>[].obs;


  // ----------------------------- STATE FLAGS -----------------------------
  final RxBool isMapReady = false.obs;
  final RxBool isLoading = false.obs;

  // ----------------------------- RECEIVER DATA ---------------------------
  final RxList<UserModel> linkedReceivers = <UserModel>[].obs;
  final RxString receiverId = "".obs;
  final RxString name = "Loading...".obs;
  final RxString profileUrl = "".obs;
  int _loadGeneration = 0;

  // ----------------------------- LOCATION DATA ---------------------------
  final RxDouble lat = 0.0.obs;
  final RxDouble lng = 0.0.obs;
  final RxString lastLocationRefresh = "Loading location...".obs;
  final RxBool isLocationStale = false.obs;
  final RxBool isLocationOutdated = false.obs;

  final Rxn<DateTime> lastLocationUpdate = Rxn<DateTime>();


  // ----------------------------- VITALS DATA -----------------------------
  final RxString heartRate = "--".obs;
  final RxString oxygen = "--".obs;
  final RxBool fallDetected = false.obs;
  final Rxn<DateTime> lastVitalsUpdate = Rxn<DateTime>();
  final RxBool isVitalsStale = false.obs;
  final RxString vitalsStatusMessage = "".obs;

  // ----------------------------- DEVICE STATUS ---------------------------
  final RxBool fitbitConnected = false.obs;
  final RxInt battery = 0.obs;
  final RxBool isCharging = false.obs;
  final Rxn<DateTime> lastDeviceStatusUpdate = Rxn<DateTime>();
  final RxBool isBatteryStale = false.obs;
  final RxString batteryAgeText = "".obs;
  final RxBool notificationsGranted = true.obs;
  String? _activeSosAlertId;
  bool _promptedNotificationPermission = false;
  StreamSubscription<AuthState>? _authStateSub;
  // ----------------------------- MOOD DATA -----------------------------
  final RxString receiverMood = "".obs;
  final RxBool moodAvailable = false.obs;


  // ----------------------------- CONTROLLERS -----------------------------
  GoogleMapController? mapCtrl;
  VoidCallback? _unsubscribeLocation;
  RealtimeChannel? vitalsChannel;
  RealtimeChannel? stepsChannel;
  RealtimeChannel? sosChannel;
  RealtimeChannel? moodChannel;
  RealtimeChannel? deviceStatusChannel;
  Timer? _vitalsFreshnessTimer;
  Timer? _moodReconnectTimer;
  Timer? _sosReconnectTimer;
  int _moodChannelGeneration = 0;
  bool _moodChannelSubscribed = false;
  bool _sosChannelSubscribed = false;
  int _deviceStatusGen = 0;
  int _vitalsGen = 0;
  int _stepsGen = 0;
  int _sosGen = 0;

  // Clinical alert thresholds are intentionally unconfigured pending clinician
  // sign-off (do NOT invent HR/SpO2 clinical bounds in client code).
  double? minHeartRateAlertBpm;
  double? maxHeartRateAlertBpm;
  double? minOxygenAlertPercent;

  @override
  void onInit() {
    super.onInit();

    debugPrint("👨‍⚕️ CaregiverDashboardController INIT");


    final uid = supabase.auth.currentUser?.id;
    if (kDebugMode) debugPrint("🔗 Auth UID used for care_links query: $uid");

    syncFcmToken();
    _setupNativeAuthListener();
    unawaited(_syncNativeAuthContext());
    unawaited(refreshNotificationPermissionStatus());
  }

  void _setupNativeAuthListener() {
    if (!NativeGeofenceService.isSupported) return;
    _authStateSub?.cancel();
    _authStateSub = supabase.auth.onAuthStateChange.listen((data) {
      if (data.session == null) return;
      unawaited(_syncNativeAuthContext());
    });
  }

  Future<void> _syncNativeAuthContext() async {
    if (!NativeGeofenceService.isSupported) return;
    final session = supabase.auth.currentSession;
    final user = supabase.auth.currentUser;
    if (session == null || user == null) return;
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
    );
  }

  Future<void> refreshNotificationPermissionStatus() async {
    if (kIsWeb || isClosed) return;
    try {
      final granted = await NotificationService.hasPermission();
      if (!isClosed) {
        notificationsGranted.value = granted;
      }
    } catch (e) {
      debugPrint('⚠️ Notification permission check error: $e');
    }
  }

  DateTime? _lastResumeAt;
  static const Duration _resumeCooldown = Duration(seconds: 3);

  /// Refreshes caregiver state and ensures mood Realtime is active on app resume.
  Future<void> onAppResumed() async {
    if (isClosed) return;
    final now = DateTime.now();
    if (_lastResumeAt != null && now.difference(_lastResumeAt!) < _resumeCooldown) {
      return;
    }
    _lastResumeAt = now;
    unawaited(refreshNotificationPermissionStatus());
    unawaited(_syncNativeAuthContext());
    unawaited(fetchLatestLocation());
    unawaited(fetchDeviceStatus());
    unawaited(fetchUnhandledSOS());
    unawaited(fetchReceiverMood());
    if (receiverId.value.isNotEmpty) {
      _startVitalsFreshnessTimer();
      if (!_moodChannelSubscribed) {
        subscribeToMoodRealtime();
      }
      if (!_sosChannelSubscribed) {
        subscribeToSOS();
      }
    }
  }

  /// Pauses periodic UI-only freshness/reconnect timers while app is backgrounded.
  void onAppBackgrounded() {
    _vitalsFreshnessTimer?.cancel();
    _vitalsFreshnessTimer = null;
    _moodReconnectTimer?.cancel();
    _moodReconnectTimer = null;
    _sosReconnectTimer?.cancel();
    _sosReconnectTimer = null;
  }
  @override
  void onReady() {
    super.onReady();
    loadReceiver();
    debugPrint("🔗 loadReceiver() CALLED");
    unawaited(_maybePromptNotificationPermission());
  }

  Future<void> _maybePromptNotificationPermission() async {
    if (kIsWeb || _promptedNotificationPermission || isClosed) return;
    _promptedNotificationPermission = true;
    try {
      final alreadyGranted = await NotificationService.hasPermission();
      if (alreadyGranted || isClosed) return;
      if (Get.context != null && Get.isDialogOpen != true) {
        final agreed = await Get.dialog<bool>(
          AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: const Text('Allow Emergency & Care Alerts'),
            content: const Text(
              'ElderCare needs notification permission so SOS emergencies, missed dose alerts, safe zone updates, and messages reach you immediately.',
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
      debugPrint('⚠️ Caregiver notification permission setup skipped: $e');
    } finally {
      await refreshNotificationPermissionStatus();
    }
  }


  @override
  void onClose() {
    _authStateSub?.cancel();
    _authStateSub = null;
    _vitalsFreshnessTimer?.cancel();
    _vitalsFreshnessTimer = null;
    _moodReconnectTimer?.cancel();
    _moodReconnectTimer = null;
    _sosReconnectTimer?.cancel();
    _sosReconnectTimer = null;
    _moodChannelGeneration++;
    _deviceStatusGen++;
    _vitalsGen++;
    _stepsGen++;
    _sosGen++;
    _moodChannelSubscribed = false;
    _sosChannelSubscribed = false;
    _cleanupLocationChannel();
    mapCtrl = null;
    _mapReady = false;
    try {
      if (vitalsChannel != null) {
        vitalsChannel!.unsubscribe();
        supabase.removeChannel(vitalsChannel!);
        vitalsChannel = null;
      }
    } catch (_) {}
    try {
      if (stepsChannel != null) {
        stepsChannel!.unsubscribe();
        supabase.removeChannel(stepsChannel!);
        stepsChannel = null;
      }
    } catch (_) {}
    try {
      if (sosChannel != null) {
        sosChannel!.unsubscribe();
        supabase.removeChannel(sosChannel!);
        sosChannel = null;
      }
    } catch (_) {}
    try {
      if (moodChannel != null) {
        moodChannel!.unsubscribe();
        supabase.removeChannel(moodChannel!);
        moodChannel = null;
      }
    } catch (_) {}
    try {
      if (deviceStatusChannel != null) {
        deviceStatusChannel!.unsubscribe();
        supabase.removeChannel(deviceStatusChannel!);
        deviceStatusChannel = null;
      }
    } catch (_) {}
    super.onClose();
  }


   
  // mood/status section
   
  Future<void> fetchReceiverMood() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) return;

    try {
      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());

      final row = await supabase
          .from('mood_tracking')
          .select('mood')
          .eq('user_id', expectedRid)
          .eq('mood_date', today)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));

      if (isClosed || receiverId.value != expectedRid) return;

      if (row != null && row['mood'] != null) {
        receiverMood.value = row['mood'];
        moodAvailable.value = true;
      } else {
        receiverMood.value = "";
        moodAvailable.value = false;
      }
    } catch (e) {
      debugPrint("fetchReceiverMood error: $e");
    }
  }

  Future<void> fetchDeviceStatus() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) return;

    try {
      final row = await supabase
          .from("device_status")
          .select()
          .eq("user_id", expectedRid)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));

      if (isClosed || receiverId.value != expectedRid || row == null) return;

      battery.value = (row["battery_level"] as num?)?.toInt() ?? 0;
      fitbitConnected.value = row["fitbit_connected"] == true;
      isCharging.value = row["charging"] == true;
      lastDeviceStatusUpdate.value = AdaptiveLocationPolicy.parseServerTimestampToLocal(
        row["updated_at"]?.toString(),
      );
      _checkDeviceAndLocationFreshness();
    } catch (e) {
      debugPrint("fetchDeviceStatus error: $e");
    }
  }

  void subscribeToDeviceStatusRealtime() {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty || isClosed) return;
    final gen = ++_deviceStatusGen;

    if (deviceStatusChannel != null) {
      try {
        deviceStatusChannel!.unsubscribe();
        supabase.removeChannel(deviceStatusChannel!);
      } catch (_) {}
      deviceStatusChannel = null;
    }

    deviceStatusChannel = supabase.channel("device_status_$expectedRid")
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: "public",
        table: "device_status",
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: "user_id",
          value: expectedRid,
        ),
        callback: (payload) {
          if (isClosed || gen != _deviceStatusGen || receiverId.value != expectedRid) return;
          final row = payload.newRecord;
          if (row.isEmpty) return;
          battery.value = (row["battery_level"] as num?)?.toInt() ?? battery.value;
          fitbitConnected.value = row["fitbit_connected"] == true;
          isCharging.value = row["charging"] == true;
          lastDeviceStatusUpdate.value =
              AdaptiveLocationPolicy.parseServerTimestampToLocal(
                row["updated_at"]?.toString(),
              ) ??
                  DateTime.now();
          _checkDeviceAndLocationFreshness();
        },
      )
      ..subscribe((status, [error]) {
        if (isClosed || gen != _deviceStatusGen) return;
        if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut) {
          debugPrint('⚠️ device_status_$expectedRid status=$status err=$error');
        }
      });
  }





   
  void _resetReceiverScopedState() {
    name.value = "Loading...";
    profileUrl.value = "";
    lat.value = 0.0;
    lng.value = 0.0;
    lastLocationRefresh.value = "Loading location...";
    lastLocationUpdate.value = null;
    isLocationStale.value = false;
    isLocationOutdated.value = false;
    heartRate.value = "--";
    oxygen.value = "--";
    fallDetected.value = false;
    lastVitalsUpdate.value = null;
    isVitalsStale.value = false;
    vitalsStatusMessage.value = "";
    fitbitConnected.value = false;
    battery.value = 0;
    isCharging.value = false;
    lastDeviceStatusUpdate.value = null;
    isBatteryStale.value = false;
    batteryAgeText.value = "";
    receiverMood.value = "";
    moodAvailable.value = false;
    steps.value = "--";
    heartRateHistory.clear();
    oxygenHistory.clear();
    _activeSosAlertId = null;
  }

  /// Switches the active care receiver (supports 0, 1, or 5+ receivers cleanly).
  Future<void> switchReceiver(String newReceiverId) async {
    if (newReceiverId.isEmpty || newReceiverId == receiverId.value) return;
    await loadReceiver(preferredReceiverId: newReceiverId);
  }

  // LOAD RECEIVER LINK

  Future<void> loadReceiver({String? preferredReceiverId}) async {
    final gen = ++_loadGeneration;
    debugPrint("🔗 loadReceiver started (gen=$gen)");
    isLoading.value = true;

    final uid = supabase.auth.currentUser?.id;
    if (kDebugMode) debugPrint("👤 Caregiver UID: $uid");

    if (uid == null) {
      name.value = "User not logged in";
      isMapReady.value = true;
      isLoading.value = false;
      return;
    }

    try {
      final links = await supabase
          .from("care_links")
          .select("receiver_id")
          .eq("caregiver_id", uid)
          .timeout(const Duration(seconds: 15));

      if (gen != _loadGeneration || isClosed) return;

      final linkIds = links
          .map((row) => row["receiver_id"]?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();

      if (linkIds.isEmpty) {
        linkedReceivers.clear();
        receiverId.value = "";
        _resetReceiverScopedState();
        name.value = "No Care Receiver Linked";
        if (Get.isRegistered<NavController>()) {
          Get.find<NavController>().clearReceiver();
        }
        if (Get.isRegistered<TaskController>()) {
          Get.find<TaskController>().resetState();
        }
        if (Get.isRegistered<EventsController>()) {
          Get.find<EventsController>().resetState();
        }
        isMapReady.value = true;
        isLoading.value = false;
        return;
      }

      // Populate receiver directory for switcher UI (safe RPC, never exposes PII).
      final userRepo = Get.isRegistered<UserRepository>()
          ? Get.find<UserRepository>()
          : UserRepository();
      final partners = await userRepo.getLinkedPartnerProfiles();
      if (gen != _loadGeneration || isClosed) return;

      final partnerMap = {for (final p in partners) p.id: p};
      linkedReceivers.assignAll(
        linkIds.map(
          (id) =>
              partnerMap[id] ??
              UserModel(id: id, fullName: 'Care Receiver', role: 'receiver'),
        ),
      );

      final selectedId = (preferredReceiverId != null &&
              linkIds.contains(preferredReceiverId))
          ? preferredReceiverId
          : (linkIds.contains(receiverId.value)
              ? receiverId.value
              : linkIds.first);

      final changedReceiver = receiverId.value != selectedId;
      receiverId.value = selectedId;
      if (changedReceiver) {
        _resetReceiverScopedState();
        _cleanupLocationChannel();
      }

      if (Get.isRegistered<NavController>()) {
        Get.find<NavController>().setReceiver(selectedId);
      }

      await Future.wait([
        if (Get.isRegistered<EventsController>())
          Get.find<EventsController>().loadEventsForReceiver(selectedId),
        if (Get.isRegistered<TaskController>())
          Get.find<TaskController>().loadTasksForReceiver(selectedId),
        fetchReceiverProfile(),
        fetchReceiverMood(),
        fetchDeviceStatus(),
        fetchLatestLocation(),
        fetchLatestVitals(),
        fetchLatestSteps(),
        fetchUnhandledSOS(),
      ]);

      if (gen != _loadGeneration || isClosed) return;

      debugPrint("🧑‍🦳 Receiver ID linked: $selectedId");

      // Always attach realtime subscriptions even if a non-critical fetch had an error.
      subscribeToSOS();
      subscribeToStepsRealtime();
      subscribeToLocationRealtime();
      subscribeToVitalsRealtime();
      subscribeToMoodRealtime();
      subscribeToDeviceStatusRealtime();
      _startVitalsFreshnessTimer();
    } catch (e) {
      if (gen != _loadGeneration || isClosed) return;
      name.value = "Error loading receiver";
      debugPrint("ERROR: $e");
    }

    if (gen == _loadGeneration && !isClosed) {
      isMapReady.value = true;
      isLoading.value = false;
    }
  }

   
  // FETCH PROFILE
   
  Future<void> fetchReceiverProfile() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) return;

    final userRepo = Get.isRegistered<UserRepository>()
        ? Get.find<UserRepository>()
        : UserRepository();

    final user = await userRepo.getLinkedPartnerProfile(expectedRid);
    if (isClosed || receiverId.value != expectedRid) return;

    name.value = user?.fullName ?? "Unknown Receiver";
    profileUrl.value = user?.profileImage ?? "";
  }

   
  // FETCH LATEST LOCATION
   
  // Replace existing fetchLatestLocation() with this
  Future<void> fetchLatestLocation() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) {
      if (kDebugMode) debugPrint("fetchLatestLocation: receiverId empty");
      return;
    }

    try {
      final row = await supabase
          .from('user_locations')
          .select('latitude, longitude, updated_at')
          .eq('user_id', expectedRid)
          .order('updated_at', ascending: false)
          .limit(1)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));

      if (isClosed || receiverId.value != expectedRid) return;

      if (kDebugMode) debugPrint('fetchLatestLocation raw: $row');

      if (row == null) {
        // no location: still allow UI to load
        isMapReady.value = true;
        return;
      }

      // Support multiple possible key names safely
      double? targetLat;
      double? targetLng;
      if (row['latitude'] != null && row['longitude'] != null) {
        targetLat = (row['latitude'] as num).toDouble();
        targetLng = (row['longitude'] as num).toDouble();
      } else if (row['lat'] != null && row['lng'] != null) {
        targetLat = (row['lat'] as num).toDouble();
        targetLng = (row['lng'] as num).toDouble();
      }

      if (targetLat == null || targetLng == null) {
        debugPrint('fetchLatestLocation: coordinates missing in row');
        isMapReady.value = true;
        return;
      }

      lat.value = targetLat;
      lng.value = targetLng;

      final updated = row['updated_at']?.toString();
      if (updated != null) {
        final parsed = AdaptiveLocationPolicy.parseServerTimestampToLocal(updated);
        if (parsed != null) {
          lastLocationUpdate.value = parsed;
          _checkDeviceAndLocationFreshness();
        } else {
          lastLocationRefresh.value = "Last updated $updated";
        }
      }
      if (kDebugMode) debugPrint('fetchLatestLocation raw: $row');
      // make UI visible
      isMapReady.value = true;

      // animate if map exists
      if (mapCtrl != null) {
        _animateMap();
      }
    } catch (e) {
      debugPrint('fetchLatestLocation error: $e');
      isMapReady.value = true; // let UI render even on error
    }
  }



   
  // SUBSCRIBE REALTIME LOCATION (CONSOLIDATED SINGLETON CHANNEL)
  void subscribeToLocationRealtime() {
    if (receiverId.value.isEmpty) return;

    _cleanupLocationChannel();

    _unsubscribeLocation = LocationRealtimeManager.instance.subscribe(
      receiverId.value,
      (update) {
        if (kDebugMode) {
          debugPrint("📡 Broadcast location received: ${update.latitude}, ${update.longitude}");
        }
        lat.value = update.latitude;
        lng.value = update.longitude;
        lastLocationUpdate.value = update.updatedAt;
        _checkDeviceAndLocationFreshness();

        if (!isMapReady.value) isMapReady.value = true;
        _animateMap();
      },
    );
  }

  void _cleanupLocationChannel() {
    _unsubscribeLocation?.call();
    _unsubscribeLocation = null;
  }





   
  // FETCH VITALS
   
  Future<void> fetchLatestVitals() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) {
      debugPrint("fetchLatestVitals: NO RECEIVER ID");
      return;
    }

    final cacheKey = CacheService.userKey(expectedRid, 'vitals');

    // 1. Load cached vitals first for instant display / offline support
    final cached = CacheService.instance.get<Map<String, dynamic>>(
      cacheKey,
      fromJson: (json) => Map<String, dynamic>.from(json as Map),
    );

    if (cached != null) {
      final data = cached.data;
      if (data['heart_rate'] != null) heartRate.value = data['heart_rate'].toString();
      if (data['oxygen'] != null) oxygen.value = data['oxygen'].toString();
      if (data['fall_detected'] != null) fallDetected.value = data['fall_detected'] == true;
      if (data['timestamp'] != null) {
        lastVitalsUpdate.value = DateTime.tryParse(data['timestamp'].toString())?.toLocal();
      }
      _checkVitalsFreshness();
    }

    try {
      // Query the latest row per vital type so frequent readings of one vital
      // never crowd out older readings of another vital.
      final results = await Future.wait([
        supabase
            .from("health_vitals")
            .select()
            .eq("user_id", expectedRid)
            .eq("type", "heart_rate")
            .order("timestamp", ascending: false)
            .limit(1)
            .timeout(const Duration(seconds: 15)),
        supabase
            .from("health_vitals")
            .select()
            .eq("user_id", expectedRid)
            .eq("type", "oxygen")
            .order("timestamp", ascending: false)
            .limit(1)
            .timeout(const Duration(seconds: 15)),
        supabase
            .from("health_vitals")
            .select()
            .eq("user_id", expectedRid)
            .eq("type", "fall_detected")
            .order("timestamp", ascending: false)
            .limit(1)
            .timeout(const Duration(seconds: 15)),
      ]);

      if (isClosed || receiverId.value != expectedRid) return;

      final hrRow = results[0].isNotEmpty ? results[0].first : null;
      final oxyRow = results[1].isNotEmpty ? results[1].first : null;
      final fallRow = results[2].isNotEmpty ? results[2].first : null;

      if (hrRow == null && oxyRow == null && fallRow == null) {
        return;
      }

      DateTime? newestTs;
      void considerTimestamp(dynamic raw) {
        if (raw == null) return;
        final parsed = DateTime.tryParse(raw.toString())?.toLocal();
        if (parsed != null && (newestTs == null || parsed.isAfter(newestTs!))) {
          newestTs = parsed;
        }
      }

      // HEART
      if (hrRow?["value"] != null) {
        final hr = (hrRow!["value"] as num).toDouble();
        heartRate.value = hr.round().toString();
        considerTimestamp(hrRow["timestamp"]);
      }

      // OXYGEN
      if (oxyRow?["value"] != null) {
        final oxy = (oxyRow!["value"] as num).toDouble();
        oxygen.value = oxy.round().toString();
        considerTimestamp(oxyRow["timestamp"]);
      }

      // FALL
      if (fallRow?["value"] != null) {
        fallDetected.value =
            fallRow!["value"] == 1 || fallRow["value"] == true;
        considerTimestamp(fallRow["timestamp"]);
      }

      lastVitalsUpdate.value = newestTs ?? DateTime.now();
      _checkVitalsFreshness();
      _startVitalsFreshnessTimer();

      // Persist latest readings to cache
      await CacheService.instance.set(cacheKey, {
        'heart_rate': heartRate.value,
        'oxygen': oxygen.value,
        'fall_detected': fallDetected.value,
        'timestamp': lastVitalsUpdate.value?.toUtc().toIso8601String(),
      });
    } catch (e) {
      debugPrint("fetchLatestVitals network warning: $e");
      isVitalsStale.value = true;
      vitalsStatusMessage.value = "Offline • Cached data";
    }
  }

  void _startVitalsFreshnessTimer() {
    _vitalsFreshnessTimer?.cancel();
    _vitalsFreshnessTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) {
        if (!isClosed) {
          _checkVitalsFreshness();
          _checkDeviceAndLocationFreshness();
        }
      },
    );
  }

  /// Pure compact age formatter shared across caregiver UI (`Now`, `1m`, `10m`, `1h`, `1d`).
  static String formatCompactAge(DateTime? last, DateTime now) {
    if (last == null) return "Sync";
    final diff = now.difference(last);
    if (diff.inMinutes < 1) return "Now";
    if (diff.inMinutes < 60) return "${diff.inMinutes}m";
    if (diff.inHours < 24) return "${diff.inHours}h";
    return "${diff.inDays}d";
  }

  /// Formats the location freshness subtitle shown on the caregiver dashboard.
  static String formatLocationStatus(
    DateTime? last,
    DateTime now, {
    bool isStale = false,
  }) {
    if (last == null) return "Location unavailable";
    final diff = now.difference(last);
    final stale = isStale || diff > const Duration(minutes: 15);
    final ageStr = _formatDateTimeAgoStatic(last, now);
    if (stale) return "Location stale • $ageStr";
    if (diff.inMinutes < 1) return "Last updated just now";
    return "Last updated $ageStr";
  }

  static String _formatDateTimeAgoStatic(DateTime local, DateTime now) {
    final diff = now.difference(local);
    if (diff.inMinutes < 1) return "just now";
    if (diff.inHours < 1) return "${diff.inMinutes}m ago";
    if (diff.inDays < 1) return "${diff.inHours}h ago";
    return "${diff.inDays}d ago";
  }

  void _checkDeviceAndLocationFreshness() {
    final now = DateTime.now();

    final locTs = lastLocationUpdate.value;
    if (locTs != null) {
      final locDiff = now.difference(locTs);
      isLocationOutdated.value = locDiff >= const Duration(minutes: 60);
      isLocationStale.value = locDiff > const Duration(minutes: 15);
      lastLocationRefresh.value = formatLocationStatus(
        locTs,
        now,
        isStale: isLocationStale.value,
      );
    } else {
      isLocationStale.value = false;
      isLocationOutdated.value = false;
    }

    final batTs = lastDeviceStatusUpdate.value;
    if (batTs != null) {
      final batDiff = now.difference(batTs);
      isBatteryStale.value = batDiff > const Duration(minutes: 30);
      batteryAgeText.value = formatCompactAge(batTs, now);
    } else {
      isBatteryStale.value = true;
      batteryAgeText.value = "";
    }
  }

  /// Applies a `mood_tracking` row payload for today (used by Realtime callback
  /// and unit tests). Clears stale mood when a different date is reported.
  @visibleForTesting
  void applyMoodRealtimeRecord(Map<String, dynamic> record, {DateTime? now}) {
    final today = DateFormat('yyyy-MM-dd').format(now ?? DateTime.now());
    final recDate = record['mood_date']?.toString();
    final moodValue = record['mood']?.toString();

    if (recDate != null &&
        recDate.startsWith(today) &&
        moodValue != null &&
        moodValue.isNotEmpty) {
      receiverMood.value = moodValue;
      moodAvailable.value = true;
      debugPrint("🙂 Mood updated from Realtime → $moodValue ($recDate)");
    } else if (recDate != null && recDate.isNotEmpty && !recDate.startsWith(today)) {
      // Clear stale previous-day mood when date rolls over.
      receiverMood.value = "";
      moodAvailable.value = false;
    }
  }

  void _scheduleMoodReconnect(int generation) {
    if (isClosed || generation != _moodChannelGeneration) return;
    _moodReconnectTimer?.cancel();
    _moodReconnectTimer = Timer(const Duration(seconds: 3), () {
      if (isClosed ||
          generation != _moodChannelGeneration ||
          receiverId.value.isEmpty) {
        return;
      }
      debugPrint("🔄 Re-subscribing mood_tracking Realtime channel");
      subscribeToMoodRealtime();
    });
  }

  void subscribeToMoodRealtime() {
    if (receiverId.value.isEmpty || isClosed) return;

    final gen = ++_moodChannelGeneration;
    _moodReconnectTimer?.cancel();
    _moodReconnectTimer = null;
    _moodChannelSubscribed = false;

    if (moodChannel != null) {
      try {
        moodChannel!.unsubscribe();
        supabase.removeChannel(moodChannel!);
      } catch (_) {}
      moodChannel = null;
    }

    final channel = supabase.channel("mood_${receiverId.value}");
    moodChannel = channel;

    channel
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: "public",
        table: "mood_tracking",
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: "user_id",
          value: receiverId.value,
        ),
        callback: (payload) {
          if (isClosed || gen != _moodChannelGeneration) return;
          applyMoodRealtimeRecord(payload.newRecord);
        },
      )
      ..subscribe((status, [error]) {
        if (isClosed || gen != _moodChannelGeneration) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _moodChannelSubscribed = true;
          debugPrint("✅ Subscribed to mood_${receiverId.value}");
        } else if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.closed) {
          _moodChannelSubscribed = false;
          debugPrint(
            "⚠️ mood_${receiverId.value} channel status=$status err=$error",
          );
          _scheduleMoodReconnect(gen);
        }
      });
  }

  void _checkVitalsFreshness() {
    if (lastVitalsUpdate.value == null) {
      isVitalsStale.value = true;
      vitalsStatusMessage.value = "";
      return;
    }
    final diff = DateTime.now().difference(lastVitalsUpdate.value!);
    if (diff.inMinutes > 15) {
      isVitalsStale.value = true;
      if (diff.inHours >= 1) {
        vitalsStatusMessage.value = "Stale • ${diff.inHours}h ago";
      } else {
        vitalsStatusMessage.value = "Stale • ${diff.inMinutes}m ago";
      }
    } else {
      isVitalsStale.value = false;
      vitalsStatusMessage.value = "Live";
    }
  }



   
  // SUBSCRIBE REALTIME VITALS
   
  void subscribeToVitalsRealtime() {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty || isClosed) return;
    final gen = ++_vitalsGen;

    if (vitalsChannel != null) {
      try {
        vitalsChannel!.unsubscribe();
        supabase.removeChannel(vitalsChannel!);
      } catch (_) {}
      vitalsChannel = null;
    }

    vitalsChannel = supabase.channel("vitals_$expectedRid");

    vitalsChannel!
        .onPostgresChanges(
      event: PostgresChangeEvent.insert,
      schema: "public",
      table: "health_vitals",
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: "user_id",
        value: expectedRid,
      ),
      callback: (payload) {
        if (isClosed || gen != _vitalsGen || receiverId.value != expectedRid) return;
        final row = payload.newRecord;
        final rawVal = row["value"];

        switch (row["type"]) {
          case "heart_rate":
            final hr = rawVal is num ? rawVal.toDouble() : double.tryParse(rawVal?.toString() ?? '');
            if (hr != null) {
              heartRate.value = hr.round().toString();
              heartRateHistory.add(hr);
              if (heartRateHistory.length > 20) heartRateHistory.removeAt(0);
            }
            break;

          case "oxygen":
            final oxy = rawVal is num ? rawVal.toDouble() : double.tryParse(rawVal?.toString() ?? '');
            if (oxy != null) {
              oxygen.value = oxy.round().toString();
              oxygenHistory.add(oxy);
              if (oxygenHistory.length > 20) oxygenHistory.removeAt(0);
            }
            break;

          case "fall_detected":
            final isFall = rawVal == 1 || rawVal == true || rawVal?.toString() == '1';
            final wasFall = fallDetected.value;
            fallDetected.value = isFall;
            if (isFall && !wasFall) {
              unawaited(EmergencyAlertService.trigger());
              _showSOSDialog(
                {'message': 'A possible fall was detected on the receiver\'s device.'},
                isFall: true,
              );
            }
            break;
        }

        final rawTs = row["timestamp"]?.toString();
        lastVitalsUpdate.value = (rawTs != null ? DateTime.tryParse(rawTs)?.toLocal() : null) ?? DateTime.now();
        isVitalsStale.value = false;
        vitalsStatusMessage.value = "Live";
      },
    ).subscribe((status, [error]) {
      if (isClosed || gen != _vitalsGen) return;
      if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut) {
        debugPrint('⚠️ vitals_$expectedRid status=$status err=$error');
      }
    });
  }

   
  // MAP HANDLING
   
  void onMapCreated(GoogleMapController c) {
    if (isClosed) return;
    mapCtrl = c;
    _mapReady = true;
    isMapReady.value = true;

    _animateMap(force: true);
  }

  void onMapDisposed() {
    mapCtrl = null;
    _mapReady = false;
  }

   
  // MANUAL REFRESH
   
  RxBool isRefreshing = false.obs;

  Future<void> refreshData() async {
    if (isRefreshing.value) return;

    try {
      isRefreshing.value = true;
      debugPrint("🔄 FULL DASHBOARD REFRESH STARTED");

      final stopwatch = Stopwatch()..start();

      // Run independent fetches in parallel (FAST + PRODUCTION READY)
      await Future.wait([
        fetchLatestLocation(),
        fetchLatestVitals(),
        fetchDeviceStatus(),
        fetchReceiverMood(),
        fetchLatestSteps(),
        _refreshTasks(),
        _refreshEvents(),
      ]);

      stopwatch.stop();
      debugPrint("✅ Dashboard refreshed in ${stopwatch.elapsedMilliseconds}ms");
    } catch (e) {
      debugPrint("❌ Refresh error: $e");
    } finally {
      isRefreshing.value = false;
    }
  }

   
// UTILS


  bool _mapReady = false;
  DateTime? _lastCameraMove;

  bool get _isHomeTabVisible {
    if (!Get.isRegistered<NavController>()) return true;
    return Get.find<NavController>().selectedIndex.value == 0;
  }

  void _animateMap({bool force = false}) {
    if (!_mapReady || mapCtrl == null) return;
    if (!force && !_isHomeTabVisible) return;
    if (lat.value == 0.0 || lng.value == 0.0) return;

    // throttle camera moves (VERY IMPORTANT)
    if (!force &&
        _lastCameraMove != null &&
        DateTime.now().difference(_lastCameraMove!).inSeconds < 2) {
      return;
    }

    _lastCameraMove = DateTime.now();

    try {
      mapCtrl!.animateCamera(
        CameraUpdate.newLatLngZoom(
          LatLng(lat.value, lng.value),
          15,
        ),
      );
    } catch (e) {
      debugPrint("⚠️ animateCamera skipped safely: $e");
    }
  }

// ====================== STEPS ======================
  RxString steps = "--".obs;
  RxBool isStepsFromCache = false.obs;

  Future<void> fetchLatestSteps() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) return;

    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final cacheKey = CacheService.userKey(expectedRid, 'steps:$today');

    final cached = CacheService.instance.get<Map<String, dynamic>>(
      cacheKey,
      fromJson: (j) => Map<String, dynamic>.from(j as Map),
    );
    if (cached != null && cached.data['steps'] != null) {
      steps.value = cached.data['steps'].toString();
      isStepsFromCache.value = true;
    }

    try {
      final row = await supabase
          .from("steps_data")
          .select("steps, date")
          .eq("user_id", expectedRid)
          .eq("date", today)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));

      if (isClosed || receiverId.value != expectedRid) return;

      if (row != null && row["steps"] != null) {
        final value = row["steps"].toString();
        steps.value = value;
        isStepsFromCache.value = false;
        await CacheService.instance.set(cacheKey, {
          'steps': value,
          'date': today,
        });
      } else {
        steps.value = "0";
        isStepsFromCache.value = false;
        await CacheService.instance.set(cacheKey, {
          'steps': '0',
          'date': today,
        });
      }
    } catch (e) {
      debugPrint("fetchLatestSteps error: $e");
      if (cached != null && cached.data['steps'] != null) {
        isStepsFromCache.value = true;
      }
    }
  }

  void subscribeToStepsRealtime() {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty || isClosed) return;
    final gen = ++_stepsGen;

    if (stepsChannel != null) {
      try {
        stepsChannel!.unsubscribe();
        supabase.removeChannel(stepsChannel!);
      } catch (_) {}
      stepsChannel = null;
    }

    stepsChannel = supabase.channel("steps_$expectedRid");

    stepsChannel!.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: "public",
      table: "steps_data",
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: "user_id",
        value: expectedRid,
      ),
      callback: (payload) {
        if (isClosed || gen != _stepsGen || receiverId.value != expectedRid) return;
        final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
        final rowDate = payload.newRecord["date"]?.toString();
        if (rowDate != null && rowDate != today) return;
        final newSteps = payload.newRecord["steps"];
        if (newSteps != null) {
          steps.value = newSteps.toString();
        }
      },
    ).subscribe((status, [error]) {
      if (isClosed || gen != _stepsGen) return;
      if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut) {
        debugPrint('⚠️ steps_$expectedRid status=$status err=$error');
      }
    });
  }

// sos implementation

  Future<Set<String>> _flushPendingHandledSosAlerts() async {
    final pendingIds = await NativeAlarmService.getPendingHandledSosIds();
    if (pendingIds.isEmpty) return const {};
    final confirmedIds = <String>[];
    final stillPending = <String>{};
    for (final alertId in pendingIds) {
      try {
        await supabase
            .from('sos_alerts')
            .update({'handled': true})
            .eq('id', alertId);
        confirmedIds.add(alertId);
      } catch (e) {
        debugPrint("⚠️ Flushing pending handled SOS $alertId failed: $e");
        stillPending.add(alertId);
      }
    }
    if (confirmedIds.isNotEmpty) {
      await NativeAlarmService.clearPendingHandledSosIds(confirmedIds);
    }
    return stillPending;
  }

  Future<void> fetchUnhandledSOS() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) return;
    try {
      final stillPendingHandled = await _flushPendingHandledSosAlerts();
      if (isClosed || receiverId.value != expectedRid) return;
      final row = await supabase
          .from('sos_alerts')
          .select()
          .eq('user_id', expectedRid)
          .eq('handled', false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));

      if (isClosed || receiverId.value != expectedRid) return;

      if (row != null) {
        final alertId = row['id']?.toString();
        if (alertId != null && stillPendingHandled.contains(alertId)) {
          debugPrint("🚨 Skipping locally dismissed SOS $alertId pending offline sync");
          return;
        }
        if (alertId != null && alertId != _activeSosAlertId) {
          _activeSosAlertId = alertId;
          unawaited(EmergencyAlertService.trigger());
          _showSOSDialog(row);
        }
      }
    } catch (e) {
      debugPrint("⚠️ fetchUnhandledSOS error: $e");
    }
  }

  Future<void> acknowledgeSOS(String? alertId) async {
    await EmergencyAlertService.stop();
    _activeSosAlertId = null;
    if (alertId == null || alertId.isEmpty) return;
    try {
      await supabase
          .from('sos_alerts')
          .update({'handled': true})
          .eq('id', alertId)
          .timeout(const Duration(seconds: 15));
      await NativeAlarmService.clearPendingHandledSosIds([alertId]);
    } catch (e) {
      debugPrint("⚠️ acknowledgeSOS DB update error: $e");
    }
  }

  void _scheduleSosReconnect(int generation) {
    if (isClosed || generation != _sosGen) return;
    _sosReconnectTimer?.cancel();
    _sosReconnectTimer = Timer(const Duration(seconds: 3), () {
      if (isClosed || generation != _sosGen || receiverId.value.isEmpty) {
        return;
      }
      debugPrint("🔄 Re-subscribing sos Realtime channel");
      subscribeToSOS();
    });
  }

  void subscribeToSOS() {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty || isClosed) {
      debugPrint("🚨 SOS subscribe skipped: receiverId empty");
      return;
    }
    final gen = ++_sosGen;
    _sosReconnectTimer?.cancel();
    _sosReconnectTimer = null;
    _sosChannelSubscribed = false;

    debugPrint("🚨 Subscribing to SOS for receiver $expectedRid");

    if (sosChannel != null) {
      try {
        sosChannel!.unsubscribe();
        supabase.removeChannel(sosChannel!);
      } catch (_) {}
      sosChannel = null;
    }

    sosChannel = supabase.channel('sos_$expectedRid');

    sosChannel!
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'sos_alerts',
          filter: PostgresChangeFilter(
            column: 'user_id',
            value: expectedRid,
            type: PostgresChangeFilterType.eq,
          ),
          callback: (payload) {
            if (isClosed || gen != _sosGen || receiverId.value != expectedRid) return;
            debugPrint("🚨 SOS PAYLOAD RECEIVED: ${payload.newRecord}");
            final alertId = payload.newRecord['id']?.toString();
            if (alertId != null && alertId == _activeSosAlertId) {
              debugPrint("🚨 Skipping duplicate realtime SOS for $alertId");
              return;
            }
            _activeSosAlertId = alertId;
            unawaited(EmergencyAlertService.trigger());
            _showSOSDialog(payload.newRecord);
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'sos_alerts',
          filter: PostgresChangeFilter(
            column: 'user_id',
            value: expectedRid,
            type: PostgresChangeFilterType.eq,
          ),
          callback: (payload) {
            if (isClosed || gen != _sosGen || receiverId.value != expectedRid) return;
            final handled = payload.newRecord['handled'] == true;
            final updatedId = payload.newRecord['id']?.toString();
            if (handled && updatedId == _activeSosAlertId) {
              _activeSosAlertId = null;
              unawaited(EmergencyAlertService.stop());
            }
          },
        )
        .subscribe((status, [error]) {
          if (isClosed || gen != _sosGen) return;
          if (status == RealtimeSubscribeStatus.subscribed) {
            _sosChannelSubscribed = true;
          } else if (status == RealtimeSubscribeStatus.channelError ||
              status == RealtimeSubscribeStatus.timedOut ||
              status == RealtimeSubscribeStatus.closed) {
            _sosChannelSubscribed = false;
            debugPrint('⚠️ sos_$expectedRid status=$status err=$error');
            _scheduleSosReconnect(gen);
          }
        });

    debugPrint("✅ SOS channel subscribed");
  }

  void _showSOSDialog(Map<String, dynamic> sos, {bool isFall = false}) {
    if (Get.context == null) {
      debugPrint("⚠️ Emergency dialog skipped: no context (stopping audio so it isn't stuck)");
      unawaited(EmergencyAlertService.stop());
      return;
    }

    // Dismiss any non-SOS dialog so the emergency stop controls are NEVER blocked.
    if (Get.isDialogOpen == true) {
      Get.back();
    }

    final alertId = sos['id']?.toString();
    final message = sos['message']?.toString().trim();

    Get.dialog(
      Builder(
        builder: (dialogContext) => Dialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFFeaf4f2), Colors.white],
              ),
              borderRadius: BorderRadius.all(Radius.circular(24)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.warning_amber_rounded, size: 48, color: Colors.red),
                const SizedBox(height: 12),
                Text(
                  isFall ? "Fall Detected!" : "Emergency Alert",
                  style: GoogleFonts.nunito(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  (message != null && message.isNotEmpty)
                      ? message
                      : (isFall
                          ? "A possible fall was detected on the receiver's device."
                          : "The care receiver has triggered an SOS."),
                  textAlign: TextAlign.center,
                  style: GoogleFonts.nunito(),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () {
                          unawaited(
                            isFall
                                ? EmergencyAlertService.stop()
                                : acknowledgeSOS(alertId),
                          );
                          Navigator.of(dialogContext).pop();
                        },
                        style: OutlinedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          "Dismiss",
                          style: GoogleFonts.nunito(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () {
                          unawaited(
                            isFall
                                ? EmergencyAlertService.stop()
                                : acknowledgeSOS(alertId),
                          );
                          Navigator.of(dialogContext).pop();
                          if (Get.isRegistered<NavController>()) {
                            Get.find<NavController>().changeTab(2);
                          }
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: const Text(
                          "View Location",
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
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
      ),
      barrierDismissible: false,
    );
  }
  Future<void> syncFcmToken() async {
    if (kIsWeb) return;
    await NotificationService.syncFcmToken();
  }
  Future<void> _refreshTasks() async {
    if (receiverId.value.isEmpty) return;

    try {
      final taskController = Get.find<TaskController>();
      await taskController.loadTasksForReceiver(receiverId.value);
    } catch (_) {}
  }

  Future<void> _refreshEvents() async {
    try {
      final eventController = Get.find<EventsController>();
      await eventController.loadEventsForReceiver(receiverId.value);
    } catch (_) {}
  }






}
