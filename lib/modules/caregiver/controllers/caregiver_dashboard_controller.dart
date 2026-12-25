import 'dart:async';
import 'dart:math' as math;
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../app/utils/app_snackbar.dart';
import '../../../core/config/app_config.dart';
import '../../../core/models/user_model.dart';
import '../../../core/repositories/sos_repository.dart';
import '../../../core/repositories/user_repository.dart';
import '../../../core/services/adaptive_location_policy.dart';
import '../../../core/services/app_logger.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/emergency_alert_service.dart';
import '../../../core/services/location_freshness_helper.dart';
import '../../../core/services/location_realtime_manager.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../../core/services/native_geofence_service.dart';
import '../../../core/services/notification_service.dart';
import '../../dashboard/controllers/nav_controller.dart';
import '../../tasks/controllers/task_controller.dart';
import 'caregiver_vitals_controller.dart';
import 'location_controller.dart';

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
  String? _activeSosUserId;
  final Set<String> _sessionDismissedSosIds = {};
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

  // Per-channel lifecycle & exponential backoff state
  static const Duration resumeCooldown = Duration(seconds: 20);
  static const int maxReconnectAttempts = 6;
  static const int _maxSosFlushRetries = 3;
  static final math.Random _jitterRng = math.Random();
  DateTime? _lastResumeAt;
  bool _realtimePausedForBackground = false;

  Timer? _moodReconnectTimer;
  Timer? _vitalsReconnectTimer;
  Timer? _stepsReconnectTimer;
  Timer? _sosReconnectTimer;
  Timer? _deviceStatusReconnectTimer;
  int _moodChannelGeneration = 0;
  int _vitalsChannelGeneration = 0;
  int _stepsChannelGeneration = 0;
  int _sosChannelGeneration = 0;
  int _deviceStatusChannelGeneration = 0;

  bool _moodChannelSubscribed = false;
  bool _vitalsChannelSubscribed = false;
  bool _stepsChannelSubscribed = false;
  bool _sosChannelSubscribed = false;
  bool _deviceStatusChannelSubscribed = false;

  int _moodReconnectAttempt = 0;
  int _vitalsReconnectAttempt = 0;
  int _stepsReconnectAttempt = 0;
  int _sosReconnectAttempt = 0;
  int _deviceStatusReconnectAttempt = 0;

  /// Pure exponential backoff helper with jitter capped at 60s (unit-testable).
  static Duration computeReconnectBackoff(
    int attempt, {
    double jitterFraction = 0.0,
    int baseSeconds = 2,
    int maxSeconds = 60,
  }) {
    final safeAttempt = attempt < 0 ? 0 : attempt;
    final exp = math.min(maxSeconds, baseSeconds * (1 << math.min(safeAttempt, 6)));
    final clampedJitter = jitterFraction.clamp(0.0, 1.0);
    final jitterMs = (clampedJitter * 1000).round();
    return Duration(seconds: exp, milliseconds: jitterMs);
  }

  /// Pure cooldown guard for caregiver `onAppResumed()`.
  static bool shouldRunCaregiverResume({
    required DateTime? lastResumeAt,
    required DateTime now,
    Duration cooldown = resumeCooldown,
    bool force = false,
  }) {
    if (force || lastResumeAt == null) return true;
    return now.difference(lastResumeAt) >= cooldown;
  }

  /// Pure helper selecting the newest reading per vital type from a single
  /// descending query result. Delegates to [CaregiverVitalsController].
  @visibleForTesting
  static Map<String, Map<String, dynamic>> pickLatestVitalPerType(
    List<Map<String, dynamic>> rows,
  ) =>
      CaregiverVitalsController.pickLatestVitalPerType(rows);

  /// Pure helper for pruning poison-pill SOS IDs (0 rows returned or max retries reached).
  @visibleForTesting
  static ({List<String> toClear, Map<String, int> nextRetries}) computeSosFlushPrune({
    required List<String> pendingIds,
    required Set<String> updatedIds,
    required Map<String, int> existingRetries,
    int maxRetries = _maxSosFlushRetries,
  }) {
    final toClear = <String>[];
    final nextRetries = <String, int>{};
    for (final id in pendingIds) {
      if (updatedIds.contains(id)) {
        toClear.add(id);
        continue;
      }
      final count = (existingRetries[id] ?? 0) + 1;
      if (count >= maxRetries) {
        toClear.add(id);
      } else {
        nextRetries[id] = count;
      }
    }
    return (toClear: toClear, nextRetries: nextRetries);
  }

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
      role: 'caregiver',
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

  /// Pauses non-critical Realtime channels while app is backgrounded.
  /// FCM still wakes the device for SOS, alarms, and chat messages.
  void pauseRealtimeChannels() {
    if (_realtimePausedForBackground) return;
    _realtimePausedForBackground = true;
    _teardownAllRealtimeChannels();
    debugPrint("⏸️ CaregiverDashboardController paused Realtime channels for background");
  }

  /// Reconnects ONLY channels that are currently disconnected or errored.
  void resumeRealtimeChannelsIfNeeded() {
    if (isClosed || receiverId.value.isEmpty) return;
    _realtimePausedForBackground = false;
    if (_unsubscribeLocation == null) subscribeToLocationRealtime();
    if (sosChannel == null || !_sosChannelSubscribed) subscribeToSOS();
    if (vitalsChannel == null || !_vitalsChannelSubscribed) subscribeToVitalsRealtime();
    if (stepsChannel == null || !_stepsChannelSubscribed) subscribeToStepsRealtime();
    if (moodChannel == null || !_moodChannelSubscribed) subscribeToMoodRealtime();
    if (deviceStatusChannel == null || !_deviceStatusChannelSubscribed) {
      subscribeToDeviceStatusRealtime();
    }
    _startVitalsFreshnessTimer();
  }

  /// Refreshes caregiver state (cooldown-guarded) and reconnects only dead Realtime channels.
  Future<void> onAppResumed({bool force = false}) async {
    if (isClosed) return;
    _realtimePausedForBackground = false;
    unawaited(refreshNotificationPermissionStatus());
    unawaited(_syncNativeAuthContext());

    if (receiverId.value.isNotEmpty) {
      resumeRealtimeChannelsIfNeeded();
    }

    final now = DateTime.now();
    if (!shouldRunCaregiverResume(
      lastResumeAt: _lastResumeAt,
      now: now,
      force: force,
    )) {
      debugPrint("⏭️ Skipping rapid CaregiverDashboardController.onAppResumed() DB reads");
      return;
    }
    _lastResumeAt = now;

    unawaited(fetchLatestLocation());
    unawaited(fetchDeviceStatus());
    unawaited(fetchUnhandledSOS());
    unawaited(fetchReceiverMood());
  }

  /// Pauses periodic UI-only freshness/reconnect timers while app is backgrounded.
  void onAppBackgrounded() {
    _vitalsFreshnessTimer?.cancel();
    _vitalsFreshnessTimer = null;
    _moodReconnectTimer?.cancel();
    _moodReconnectTimer = null;
    _vitalsReconnectTimer?.cancel();
    _vitalsReconnectTimer = null;
    _stepsReconnectTimer?.cancel();
    _stepsReconnectTimer = null;
    _sosReconnectTimer?.cancel();
    _sosReconnectTimer = null;
    _deviceStatusReconnectTimer?.cancel();
    _deviceStatusReconnectTimer = null;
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


  void _removeChannelSafe(RealtimeChannel? ch) {
    if (ch == null) return;
    try {
      ch.unsubscribe();
      supabase.removeChannel(ch);
    } catch (_) {}
  }

  @visibleForTesting
  void teardownAllRealtimeChannelsForTest() => _teardownAllRealtimeChannels();

  /// Tears down all 5 postgres_changes channels, location broadcast subscription,
  /// freshness timer, and all pending reconnect timers cleanly.
  void _teardownAllRealtimeChannels() {
    _vitalsFreshnessTimer?.cancel();
    _vitalsFreshnessTimer = null;

    _moodReconnectTimer?.cancel();
    _moodReconnectTimer = null;
    _vitalsReconnectTimer?.cancel();
    _vitalsReconnectTimer = null;
    _stepsReconnectTimer?.cancel();
    _stepsReconnectTimer = null;
    _sosReconnectTimer?.cancel();
    _sosReconnectTimer = null;
    _deviceStatusReconnectTimer?.cancel();
    _deviceStatusReconnectTimer = null;

    _moodChannelGeneration++;
    _vitalsChannelGeneration++;
    _stepsChannelGeneration++;
    _sosChannelGeneration++;
    _deviceStatusChannelGeneration++;

    _moodChannelSubscribed = false;
    _vitalsChannelSubscribed = false;
    _stepsChannelSubscribed = false;
    _sosChannelSubscribed = false;
    _deviceStatusChannelSubscribed = false;

    _moodReconnectAttempt = 0;
    _vitalsReconnectAttempt = 0;
    _stepsReconnectAttempt = 0;
    _sosReconnectAttempt = 0;
    _deviceStatusReconnectAttempt = 0;

    _cleanupLocationChannel();

    _removeChannelSafe(vitalsChannel);
    vitalsChannel = null;
    _removeChannelSafe(stepsChannel);
    stepsChannel = null;
    _removeChannelSafe(sosChannel);
    sosChannel = null;
    _removeChannelSafe(moodChannel);
    moodChannel = null;
    _removeChannelSafe(deviceStatusChannel);
    deviceStatusChannel = null;
  }

  void _scheduleChannelReconnect({
    required String label,
    required int attempt,
    required VoidCallback onIncrement,
    required void Function(Timer) assignTimer,
    required bool Function() isStillValid,
    required VoidCallback resubscribe,
  }) {
    if (isClosed || _realtimePausedForBackground || !isStillValid()) return;
    if (attempt >= maxReconnectAttempts) {
      AppLogger.warn(
        'CaregiverDashboard',
        'Max reconnect attempts reached for $label; pausing retries',
      );
      return;
    }
    final delay = computeReconnectBackoff(
      attempt,
      jitterFraction: _jitterRng.nextDouble(),
    );
    onIncrement();
    final timer = Timer(delay, () {
      if (isClosed || _realtimePausedForBackground || !isStillValid()) return;
      if (receiverId.value.isEmpty) return;
      debugPrint("🔄 Re-subscribing $label Realtime channel (attempt=${attempt + 1})");
      resubscribe();
    });
    assignTimer(timer);
  }

  @override
  void onClose() {
    _authStateSub?.cancel();
    _authStateSub = null;
    _teardownAllRealtimeChannels();
    mapCtrl = null;
    _mapReady = false;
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
    final targetRid = receiverId.value;
    if (targetRid.isEmpty || isClosed) return;

    final gen = ++_deviceStatusChannelGeneration;
    _deviceStatusReconnectTimer?.cancel();
    _deviceStatusReconnectTimer = null;
    _deviceStatusChannelSubscribed = false;

    _removeChannelSafe(deviceStatusChannel);
    deviceStatusChannel = null;

    final channel = supabase.channel("device_status_$targetRid");
    deviceStatusChannel = channel;

    channel
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: "public",
        table: "device_status",
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: "user_id",
          value: targetRid,
        ),
        callback: (payload) {
          if (isClosed || gen != _deviceStatusChannelGeneration || receiverId.value != targetRid) return;
          final row = payload.newRecord;
          if (row.isEmpty) return;
          if (row["user_id"]?.toString() != receiverId.value) return;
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
        if (isClosed || gen != _deviceStatusChannelGeneration) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _deviceStatusChannelSubscribed = true;
          _deviceStatusReconnectAttempt = 0;
        } else if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.closed) {
          _deviceStatusChannelSubscribed = false;
          AppLogger.warn('CaregiverDashboard', 'device_status_$targetRid status=$status err=$error');
          _deviceStatusReconnectTimer?.cancel();
          _scheduleChannelReconnect(
            label: 'device_status',
            attempt: _deviceStatusReconnectAttempt,
            onIncrement: () => _deviceStatusReconnectAttempt++,
            assignTimer: (t) => _deviceStatusReconnectTimer = t,
            isStillValid: () => gen == _deviceStatusChannelGeneration,
            resubscribe: subscribeToDeviceStatusRealtime,
          );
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
    // Preserve _sessionDismissedSosIds across receiver switches so dismissed
    // alerts never re-ring on switch back. Only clear active siren if it
    // belonged to the receiver we just switched away from.
    if (_activeSosUserId != null && _activeSosUserId != receiverId.value) {
      unawaited(EmergencyAlertService.stop());
      _activeSosAlertId = null;
      _activeSosUserId = null;
    }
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
        _teardownAllRealtimeChannels();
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
      if (changedReceiver) {
        // Tear down ALL old channels BEFORE awaiting network fetches so old
        // receiver payloads can never leak into the new receiver's dashboard.
        _teardownAllRealtimeChannels();
      }
      receiverId.value = selectedId;
      if (changedReceiver) {
        _resetReceiverScopedState();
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
  Future<LocationRefreshOutcome> fetchLatestLocation() async {
    final expectedRid = receiverId.value;
    if (expectedRid.isEmpty) {
      if (kDebugMode) debugPrint("fetchLatestLocation: receiverId empty");
      return LocationRefreshOutcome.notFound;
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

      if (isClosed || receiverId.value != expectedRid) {
        return LocationRefreshOutcome.notFound;
      }

      if (kDebugMode) debugPrint('fetchLatestLocation raw: $row');

      if (row == null) {
        // no location: still allow UI to load
        isMapReady.value = true;
        return LocationRefreshOutcome.notFound;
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

      if (targetLat == null ||
          targetLng == null ||
          !AdaptiveLocationPolicy.isValidLatLng(targetLat, targetLng)) {
        debugPrint('fetchLatestLocation: coordinates missing/invalid in row');
        isMapReady.value = true;
        return LocationRefreshOutcome.invalid;
      }

      lat.value = targetLat;
      lng.value = targetLng;

      DateTime? parsedTs;
      final updated = row['updated_at']?.toString();
      if (updated != null) {
        final parsed = AdaptiveLocationPolicy.parseServerTimestampToLocal(updated);
        if (parsed != null) {
          parsedTs = parsed;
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

      return LocationController.classifyFetchedTimestamp(
        parsedTs ?? lastLocationUpdate.value,
        DateTime.now(),
      );
    } catch (e) {
      debugPrint('fetchLatestLocation error: $e');
      isMapReady.value = true; // let UI render even on error
      return LocationRefreshOutcome.error;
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

    // 1. Load cached vitals first for instant display / offline support
    final cachedData = CaregiverVitalsController.loadCached(expectedRid);
    if (cachedData != null) {
      if (cachedData['heart_rate'] != null) {
        heartRate.value = cachedData['heart_rate'].toString();
      }
      if (cachedData['oxygen'] != null) {
        oxygen.value = cachedData['oxygen'].toString();
      }
      if (cachedData['fall_detected'] != null) {
        fallDetected.value = cachedData['fall_detected'] == true;
      }
      if (cachedData['timestamp'] != null) {
        lastVitalsUpdate.value =
            DateTime.tryParse(cachedData['timestamp'].toString())?.toLocal();
      }
      _checkVitalsFreshness();
    }

    try {
      // Single bounded query selecting minimal columns (replaces 3 separate SELECT * calls).
      final rawRows = await supabase
          .from("health_vitals")
          .select("type, value, timestamp")
          .eq("user_id", expectedRid)
          .inFilter("type", const ["heart_rate", "oxygen", "fall_detected"])
          .order("timestamp", ascending: false)
          .limit(30)
          .timeout(const Duration(seconds: 15));

      if (isClosed || receiverId.value != expectedRid) return;

      final rows = (rawRows as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();

      if (rows.isEmpty) {
        return;
      }

      final latestByType = pickLatestVitalPerType(rows);
      final hrRow = latestByType["heart_rate"];
      final oxyRow = latestByType["oxygen"];
      final fallRow = latestByType["fall_detected"];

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
      await CaregiverVitalsController.saveCached(
        receiverId: expectedRid,
        heartRate: heartRate.value,
        oxygen: oxygen.value,
        fallDetected: fallDetected.value,
        timestamp: lastVitalsUpdate.value,
      );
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
  static String formatCompactAge(DateTime? last, DateTime now) =>
      LocationFreshnessHelper.formatCompactAge(last, now);

  /// Formats the location freshness subtitle shown on the caregiver dashboard.
  static String formatLocationStatus(
    DateTime? last,
    DateTime now, {
    bool isStale = false,
  }) =>
      LocationFreshnessHelper.formatLocationStatus(
        last,
        now,
        isStale: isStale,
      );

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
    _moodReconnectTimer?.cancel();
    _scheduleChannelReconnect(
      label: 'mood_tracking',
      attempt: _moodReconnectAttempt,
      onIncrement: () => _moodReconnectAttempt++,
      assignTimer: (t) => _moodReconnectTimer = t,
      isStillValid: () => generation == _moodChannelGeneration,
      resubscribe: subscribeToMoodRealtime,
    );
  }

  void subscribeToMoodRealtime() {
    final targetRid = receiverId.value;
    if (targetRid.isEmpty || isClosed) return;

    final gen = ++_moodChannelGeneration;
    _moodReconnectTimer?.cancel();
    _moodReconnectTimer = null;
    _moodChannelSubscribed = false;

    _removeChannelSafe(moodChannel);
    moodChannel = null;

    final channel = supabase.channel("mood_$targetRid");
    moodChannel = channel;

    channel
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: "public",
        table: "mood_tracking",
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: "user_id",
          value: targetRid,
        ),
        callback: (payload) {
          if (isClosed || gen != _moodChannelGeneration) return;
          if (payload.newRecord['user_id']?.toString() != receiverId.value) return;
          applyMoodRealtimeRecord(payload.newRecord);
        },
      )
      ..subscribe((status, [error]) {
        if (isClosed || gen != _moodChannelGeneration) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _moodChannelSubscribed = true;
          _moodReconnectAttempt = 0;
          debugPrint("✅ Subscribed to mood_$targetRid");
        } else if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.closed) {
          _moodChannelSubscribed = false;
          AppLogger.warn('CaregiverDashboard', 'mood_$targetRid status=$status err=$error');
          _scheduleMoodReconnect(gen);
        }
      });
  }

  void _checkVitalsFreshness() {
    final evaluated =
        CaregiverVitalsController.evaluateFreshness(lastVitalsUpdate.value, DateTime.now());
    isVitalsStale.value = evaluated.isStale;
    vitalsStatusMessage.value = evaluated.message;
  }



   
  // SUBSCRIBE REALTIME VITALS
   
  void subscribeToVitalsRealtime() {
    final targetRid = receiverId.value;
    if (targetRid.isEmpty || isClosed) return;

    final gen = ++_vitalsChannelGeneration;
    _vitalsReconnectTimer?.cancel();
    _vitalsReconnectTimer = null;
    _vitalsChannelSubscribed = false;

    _removeChannelSafe(vitalsChannel);
    vitalsChannel = null;

    final channel = supabase.channel("vitals_$targetRid");
    vitalsChannel = channel;

    channel
        .onPostgresChanges(
      event: PostgresChangeEvent.insert,
      schema: "public",
      table: "health_vitals",
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: "user_id",
        value: targetRid,
      ),
      callback: (payload) {
        if (isClosed || gen != _vitalsChannelGeneration || receiverId.value != targetRid) return;
        final row = payload.newRecord;
        if (row["user_id"]?.toString() != receiverId.value) return;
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
      if (isClosed || gen != _vitalsChannelGeneration) return;
      if (status == RealtimeSubscribeStatus.subscribed) {
        _vitalsChannelSubscribed = true;
        _vitalsReconnectAttempt = 0;
      } else if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut ||
          status == RealtimeSubscribeStatus.closed) {
        _vitalsChannelSubscribed = false;
        AppLogger.warn('CaregiverDashboard', 'vitals_$targetRid status=$status err=$error');
        _vitalsReconnectTimer?.cancel();
        _scheduleChannelReconnect(
          label: 'vitals',
          attempt: _vitalsReconnectAttempt,
          onIncrement: () => _vitalsReconnectAttempt++,
          assignTimer: (t) => _vitalsReconnectTimer = t,
          isStillValid: () => gen == _vitalsChannelGeneration,
          resubscribe: subscribeToVitalsRealtime,
        );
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

  void _showLocationRefreshFeedback(
    LocationRefreshOutcome outcome, {
    DateTime? updatedAt,
  }) {
    if (isClosed || Get.context == null) return;
    final feedback = LocationController.buildRefreshFeedback(
      outcome,
      updatedAt: updatedAt,
    );

    final Color bgColor;
    final Color fgColor;
    final IconData icon;

    if (feedback.isError) {
      bgColor = const Color(0xFFFEF2F2);
      fgColor = const Color(0xFFB91C1C);
      icon = Icons.error_outline_rounded;
    } else if (feedback.isWarning) {
      bgColor = const Color(0xFFFFF7ED);
      fgColor = const Color(0xFFB45309);
      icon = Icons.warning_amber_rounded;
    } else {
      bgColor = const Color(0xFFEDF7F4);
      fgColor = const Color(0xFF216E5D);
      icon = Icons.check_circle_outline_rounded;
    }

    AppSnackbar.show(
      feedback.title,
      feedback.message,
      snackPosition: SnackPosition.TOP,
      borderRadius: 16,
      backgroundColor: bgColor,
      colorText: fgColor,
      icon: Icon(icon, color: fgColor, size: 22),
      duration: const Duration(seconds: 3),
    );
  }

  Future<void> refreshData({bool showFeedback = false}) async {
    if (isRefreshing.value) return;

    LocationRefreshOutcome locationOutcome = LocationRefreshOutcome.error;

    try {
      isRefreshing.value = true;
      debugPrint("🔄 FULL DASHBOARD REFRESH STARTED");

      final stopwatch = Stopwatch()..start();

      // Run independent fetches in parallel (FAST + PRODUCTION READY)
      final locationFuture = fetchLatestLocation();
      await Future.wait([
        locationFuture,
        fetchLatestVitals(),
        fetchDeviceStatus(),
        fetchReceiverMood(),
        fetchLatestSteps(),
        _refreshTasks(),
        _refreshEvents(),
      ]);
      locationOutcome = await locationFuture;

      stopwatch.stop();
      debugPrint("✅ Dashboard refreshed in ${stopwatch.elapsedMilliseconds}ms");
    } catch (e) {
      debugPrint("❌ Refresh error: $e");
      locationOutcome = LocationRefreshOutcome.error;
    } finally {
      if (!isClosed) {
        isRefreshing.value = false;
      }
      if (showFeedback) {
        _showLocationRefreshFeedback(
          locationOutcome,
          updatedAt: lastLocationUpdate.value,
        );
      }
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
    final targetRid = receiverId.value;
    if (targetRid.isEmpty || isClosed) return;

    final gen = ++_stepsChannelGeneration;
    _stepsReconnectTimer?.cancel();
    _stepsReconnectTimer = null;
    _stepsChannelSubscribed = false;

    _removeChannelSafe(stepsChannel);
    stepsChannel = null;

    final channel = supabase.channel("steps_$targetRid");
    stepsChannel = channel;

    channel.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: "public",
      table: "steps_data",
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: "user_id",
        value: targetRid,
      ),
      callback: (payload) {
        if (isClosed || gen != _stepsChannelGeneration || receiverId.value != targetRid) return;
        if (payload.newRecord["user_id"]?.toString() != receiverId.value) return;
        final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
        final rowDate = payload.newRecord["date"]?.toString();
        if (rowDate != null && rowDate != today) return;
        final newSteps = payload.newRecord["steps"];
        if (newSteps != null) {
          steps.value = newSteps.toString();
        }
      },
    ).subscribe((status, [error]) {
      if (isClosed || gen != _stepsChannelGeneration) return;
      if (status == RealtimeSubscribeStatus.subscribed) {
        _stepsChannelSubscribed = true;
        _stepsReconnectAttempt = 0;
      } else if (status == RealtimeSubscribeStatus.channelError ||
          status == RealtimeSubscribeStatus.timedOut ||
          status == RealtimeSubscribeStatus.closed) {
        _stepsChannelSubscribed = false;
        AppLogger.warn('CaregiverDashboard', 'steps_$targetRid status=$status err=$error');
        _stepsReconnectTimer?.cancel();
        _scheduleChannelReconnect(
          label: 'steps',
          attempt: _stepsReconnectAttempt,
          onIncrement: () => _stepsReconnectAttempt++,
          assignTimer: (t) => _stepsReconnectTimer = t,
          isStillValid: () => gen == _stepsChannelGeneration,
          resubscribe: subscribeToStepsRealtime,
        );
      }
    });
  }

// sos implementation

  /// Formats an SOS `created_at` timestamp into a readable age + local time
  /// string so caregivers can immediately tell a live alert from an old backlog row.
  static String? formatSosTimestamp(dynamic rawCreatedAt, DateTime now) {
    final local = AdaptiveLocationPolicy.parseServerTimestampToLocal(
      rawCreatedAt?.toString(),
    );
    if (local == null) return null;
    final diff = now.difference(local);
    final timeStr = DateFormat('h:mm a').format(local);
    final dateStr = DateFormat('MMM d').format(local);
    if (diff.inMinutes < 1) return 'Just now • $timeStr';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago • $timeStr';
    if (diff.inHours < 24) return '${diff.inHours}h ago • $timeStr';
    return '${diff.inDays}d ago • $dateStr, $timeStr';
  }

  /// Returns true when an unhandled SOS alert is older than 30 minutes.
  static bool isSosAlertOld(dynamic rawCreatedAt, DateTime now) {
    final local = AdaptiveLocationPolicy.parseServerTimestampToLocal(
      rawCreatedAt?.toString(),
    );
    if (local == null) return false;
    return now.difference(local) > const Duration(minutes: 30);
  }

  Future<Set<String>> _flushPendingHandledSosAlerts() async {
    final pendingIds = await NativeAlarmService.getPendingHandledSosIds();
    if (pendingIds.isEmpty) return const {};

    final uid = supabase.auth.currentUser?.id;
    final retryKey = CacheService.userKey(uid, 'sos_ack_retries');
    Map<String, int> retries = {};
    try {
      final cached = CacheService.instance.get<Map<String, dynamic>>(
        retryKey,
        fromJson: (j) => Map<String, dynamic>.from(j as Map),
      );
      if (cached != null) {
        cached.data.forEach((k, v) {
          final parsed = (v as num?)?.toInt();
          if (parsed != null) retries[k] = parsed;
        });
      }
    } catch (_) {}

    final updatedIds = <String>{};
    try {
      updatedIds.addAll(
        await SosRepository(supabase: supabase).markHandledBatch(pendingIds),
      );
    } on PostgrestException catch (e) {
      AppLogger.warn('CaregiverDashboard', 'Batch SOS ack flush failed (${e.code}): ${e.message}');
      // Treat malformed UUID/cast errors (22P02) as poison pills so retry cap drops them cleanly.
      if (e.code == '22P02' || e.code == 'PGRST116') {
        final pruned = computeSosFlushPrune(
          pendingIds: pendingIds,
          updatedIds: const {},
          existingRetries: retries,
        );
        if (pruned.toClear.isNotEmpty) {
          await NativeAlarmService.clearPendingHandledSosIds(pruned.toClear);
        }
        try {
          if (pruned.nextRetries.isEmpty) {
            await CacheService.instance.remove(retryKey);
          } else {
            await CacheService.instance.set(retryKey, pruned.nextRetries);
          }
        } catch (_) {}
        return pruned.nextRetries.keys.toSet();
      }
      return pendingIds.toSet();
    } catch (e) {
      AppLogger.warn('CaregiverDashboard', 'Batch SOS ack flush error: $e');
      return pendingIds.toSet();
    }

    final pruned = computeSosFlushPrune(
      pendingIds: pendingIds,
      updatedIds: updatedIds,
      existingRetries: retries,
    );

    if (pruned.toClear.isNotEmpty) {
      final dropped = pruned.toClear.where((id) => !updatedIds.contains(id)).toList();
      if (dropped.isNotEmpty) {
        AppLogger.warn(
          'CaregiverDashboard',
          'Dropping ${dropped.length} poison-pill SOS ack ID(s) after 0 rows/max retries',
        );
      }
      await NativeAlarmService.clearPendingHandledSosIds(pruned.toClear);
    }

    try {
      if (pruned.nextRetries.isEmpty) {
        await CacheService.instance.remove(retryKey);
      } else {
        await CacheService.instance.set(retryKey, pruned.nextRetries);
      }
    } catch (_) {}

    return pruned.nextRetries.keys.toSet();
  }

  Future<void> fetchUnhandledSOS() async {
    final targetIds = <String>{
      if (receiverId.value.isNotEmpty) receiverId.value,
      for (final r in linkedReceivers)
        if (r.id.isNotEmpty) r.id,
    }.toList();
    if (targetIds.isEmpty) return;
    try {
      final stillPendingHandled = await _flushPendingHandledSosAlerts();
      if (isClosed) return;
      final rows = await (targetIds.length == 1
          ? supabase
              .from('sos_alerts')
              .select()
              .eq('user_id', targetIds.first)
              .eq('handled', false)
              .order('created_at', ascending: false)
              .limit(20)
              .timeout(const Duration(seconds: 15))
          : supabase
              .from('sos_alerts')
              .select()
              .inFilter('user_id', targetIds)
              .eq('handled', false)
              .order('created_at', ascending: false)
              .limit(20)
              .timeout(const Duration(seconds: 15)));
      if (isClosed) return;

      final remaining = rows
          .where((row) {
            final id = row['id']?.toString();
            if (id == null || id.isEmpty) return false;
            if (stillPendingHandled.contains(id)) return false;
            if (_sessionDismissedSosIds.contains(id)) return false;
            return true;
          })
          .toList();

      if (remaining.isEmpty) return;

      final newest = remaining.first;
      final alertId = newest['id']?.toString();
      if (alertId != null && alertId != _activeSosAlertId) {
        final allUnhandledIds = remaining
            .map((r) => r['id']?.toString() ?? '')
            .where((id) => id.isNotEmpty)
            .toList();
        final sosOwnerId = newest['user_id']?.toString();
        debugPrint(
          "🚨 Found ${remaining.length} unhandled SOS alert(s) across ${targetIds.length} receiver(s)",
        );
        _activeSosAlertId = alertId;
        _activeSosUserId = sosOwnerId;
        unawaited(EmergencyAlertService.trigger());
        _showSOSDialog(
          newest,
          unhandledIds: allUnhandledIds,
        );
      }
    } catch (e) {
      debugPrint("⚠️ fetchUnhandledSOS error: $e");
    }
  }

  Future<bool> acknowledgeSOS(String? alertId) async {
    await EmergencyAlertService.stop();
    _activeSosAlertId = null;
    if (alertId == null || alertId.isEmpty) return false;
    _sessionDismissedSosIds.add(alertId);
    try {
      final updated = await supabase
          .from('sos_alerts')
          .update({'handled': true})
          .eq('id', alertId)
          .select('id')
          .timeout(const Duration(seconds: 15));
      if (updated.isEmpty) {
        debugPrint(
          "⚠️ acknowledgeSOS updated 0 rows for id=$alertId — check RLS UPDATE policy on sos_alerts",
        );
        _showSosAckWarning(
          'Could not mark this SOS alert as handled on the server. Check connection or permissions.',
        );
        return false;
      }
      debugPrint("✅ Acknowledged SOS alert id=$alertId");
      await NativeAlarmService.clearPendingHandledSosIds([alertId]);
      return true;
    } catch (e) {
      debugPrint("⚠️ acknowledgeSOS DB update error: $e");
      _showSosAckWarning(
        'Could not mark this SOS alert as handled right now.',
      );
      return false;
    }
  }

  Future<bool> acknowledgeAllSOS(List<String> alertIds) async {
    await EmergencyAlertService.stop();
    _activeSosAlertId = null;
    final cleanIds = alertIds
        .map((id) => id.trim())
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    if (cleanIds.isEmpty) return false;
    _sessionDismissedSosIds.addAll(cleanIds);

    try {
      final updated = await supabase
          .from('sos_alerts')
          .update({'handled': true})
          .inFilter('id', cleanIds)
          .select('id')
          .timeout(const Duration(seconds: 15));
      if (updated.isEmpty) {
        debugPrint(
          "⚠️ acknowledgeAllSOS updated 0 rows for ${cleanIds.length} alert(s) — check RLS UPDATE policy",
        );
        _showSosAckWarning(
          'Could not clear the unhandled SOS alerts on the server.',
        );
        return false;
      }
      debugPrint(
        "✅ Acknowledged ${updated.length}/${cleanIds.length} SOS alert(s)",
      );
      await NativeAlarmService.clearPendingHandledSosIds(
        updated.map((r) => r['id']?.toString() ?? '').where((id) => id.isNotEmpty).toList(),
      );
      return true;
    } catch (e) {
      debugPrint("⚠️ acknowledgeAllSOS DB update error: $e");
      _showSosAckWarning(
        'Could not clear all unhandled SOS alerts right now.',
      );
      return false;
    }
  }

  void _showSosAckWarning(String message) {
    if (isClosed || Get.context == null) return;
    AppSnackbar.show(
      'SOS Dismissed Locally',
      message,
      snackPosition: SnackPosition.TOP,
      borderRadius: 16,
      backgroundColor: const Color(0xFFFFF7ED),
      colorText: const Color(0xFFB45309),
      icon: const Icon(
        Icons.warning_amber_rounded,
        color: Color(0xFFB45309),
        size: 22,
      ),
      duration: const Duration(seconds: 4),
    );
  }

  void subscribeToSOS() {
    final targetRid = receiverId.value;
    if (targetRid.isEmpty || isClosed) {
      debugPrint("🚨 SOS subscribe skipped: receiverId empty");
      return;
    }

    final gen = ++_sosChannelGeneration;
    _sosReconnectTimer?.cancel();
    _sosReconnectTimer = null;
    _sosChannelSubscribed = false;

    debugPrint("🚨 Subscribing to SOS for receiver $targetRid");

    _removeChannelSafe(sosChannel);
    sosChannel = null;

    final channel = supabase.channel('sos_$targetRid');
    sosChannel = channel;

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'sos_alerts',
          filter: PostgresChangeFilter(
            column: 'user_id',
            value: targetRid,
            type: PostgresChangeFilterType.eq,
          ),
          callback: (payload) {
            if (isClosed || gen != _sosChannelGeneration || receiverId.value != targetRid) return;
            if (payload.newRecord['user_id']?.toString() != receiverId.value) return;
            debugPrint("🚨 SOS PAYLOAD RECEIVED: ${payload.newRecord}");
            final alertId = payload.newRecord['id']?.toString();
            if (alertId != null && alertId == _activeSosAlertId) {
              debugPrint("🚨 Skipping duplicate realtime SOS for $alertId");
              return;
            }
            _activeSosAlertId = alertId;
            _activeSosUserId = payload.newRecord['user_id']?.toString() ?? receiverId.value;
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
            value: targetRid,
            type: PostgresChangeFilterType.eq,
          ),
          callback: (payload) {
            if (isClosed || gen != _sosChannelGeneration || receiverId.value != targetRid) return;
            if (payload.newRecord['user_id']?.toString() != receiverId.value) return;
            final handled = payload.newRecord['handled'] == true;
            final updatedId = payload.newRecord['id']?.toString();
            if (handled && updatedId == _activeSosAlertId) {
              _activeSosAlertId = null;
              unawaited(EmergencyAlertService.stop());
            }
          },
        )
        .subscribe((status, [error]) {
          if (isClosed || gen != _sosChannelGeneration) return;
          if (status == RealtimeSubscribeStatus.subscribed) {
            _sosChannelSubscribed = true;
            _sosReconnectAttempt = 0;
            debugPrint("✅ SOS channel subscribed");
          } else if (status == RealtimeSubscribeStatus.channelError ||
              status == RealtimeSubscribeStatus.timedOut ||
              status == RealtimeSubscribeStatus.closed) {
            _sosChannelSubscribed = false;
            AppLogger.warn('CaregiverDashboard', 'sos_$targetRid status=$status err=$error');
            _sosReconnectTimer?.cancel();
            _scheduleChannelReconnect(
              label: 'sos',
              attempt: _sosReconnectAttempt,
              onIncrement: () => _sosReconnectAttempt++,
              assignTimer: (t) => _sosReconnectTimer = t,
              isStillValid: () => gen == _sosChannelGeneration,
              resubscribe: subscribeToSOS,
            );
          }
        });
  }

  void _showSOSDialog(
    Map<String, dynamic> sos, {
    bool isFall = false,
    List<String> unhandledIds = const [],
  }) {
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
    final sosOwnerId = sos['user_id']?.toString();
    String? ownerLabel;
    if (sosOwnerId != null && sosOwnerId.isNotEmpty) {
      final match = linkedReceivers.firstWhereOrNull((r) => r.id == sosOwnerId);
      final rawName = match?.fullName?.trim();
      if (rawName != null && rawName.isNotEmpty) {
        ownerLabel = rawName;
      }
    }
    final message = sos['message']?.toString().trim();
    final now = DateTime.now();
    final timeLabel = isFall ? null : formatSosTimestamp(sos['created_at'], now);
    final isOldAlert = !isFall && isSosAlertOld(sos['created_at'], now);
    final extraCount = unhandledIds.length > 1 ? unhandledIds.length - 1 : 0;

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
                Icon(
                  Icons.warning_amber_rounded,
                  size: 48,
                  color: isOldAlert ? const Color(0xFFD97706) : Colors.red,
                ),
                const SizedBox(height: 12),
                Text(
                  isFall
                      ? "Fall Detected!"
                      : (isOldAlert ? "Past Emergency Alert" : "Emergency Alert"),
                  style: GoogleFonts.nunito(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                if (ownerLabel != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    ownerLabel,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: isOldAlert ? const Color(0xFFB45309) : Colors.red.shade700,
                    ),
                  ),
                ],
                if (timeLabel != null) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                    decoration: BoxDecoration(
                      color: isOldAlert
                          ? const Color(0xFFFFF7ED)
                          : const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isOldAlert
                            ? const Color(0xFFFCD34D)
                            : const Color(0xFFFECACA),
                      ),
                    ),
                    child: Text(
                      timeLabel,
                      style: GoogleFonts.manrope(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: isOldAlert
                            ? const Color(0xFFB45309)
                            : const Color(0xFFB91C1C),
                      ),
                    ),
                  ),
                ],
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
                if (extraCount > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    "+ $extraCount older unhandled ${extraCount == 1 ? 'alert' : 'alerts'}",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF6B7280),
                    ),
                  ),
                ],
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
                if (extraCount > 0 && !isFall) ...[
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: TextButton(
                      onPressed: () {
                        unawaited(acknowledgeAllSOS(unhandledIds));
                        Navigator.of(dialogContext).pop();
                      },
                      child: Text(
                        "Dismiss All ${unhandledIds.length} Alerts",
                        style: GoogleFonts.nunito(
                          fontWeight: FontWeight.w700,
                          color: const Color(0xFFB45309),
                        ),
                      ),
                    ),
                  ),
                ],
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
