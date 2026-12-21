import 'dart:async';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/repositories/user_repository.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/emergency_alert_service.dart';
import '../../../core/services/location_realtime_manager.dart';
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
  final RxString receiverId = "".obs;
  final RxString name = "Loading...".obs;
  final RxString profileUrl = "".obs;

  // ----------------------------- LOCATION DATA ---------------------------
  final RxDouble lat = 0.0.obs;
  final RxDouble lng = 0.0.obs;
  final RxString lastLocationRefresh = "Loading...".obs;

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
  String? _activeSosAlertId;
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
  Timer? _vitalsFreshnessTimer;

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



  }
  @override
  void onReady() {
    super.onReady();
    loadReceiver();
    debugPrint("🔗 loadReceiver() CALLED");
  }


  @override
  void onClose() {
    _vitalsFreshnessTimer?.cancel();
    _vitalsFreshnessTimer = null;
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
    super.onClose();
  }


   
  // mood/status section
   
  Future<void> fetchReceiverMood() async {
    if (receiverId.value.isEmpty) return;

    try {
      final today = DateFormat('yyyy-MM-dd').format(DateTime.now());

      final row = await supabase
          .from('mood_tracking')
          .select('mood')
          .eq('user_id', receiverId.value)
          .eq('mood_date', today)
          .maybeSingle();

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
    if (receiverId.value.isEmpty) return;

    try {
      final row = await supabase
          .from("device_status")
          .select()
          .eq("user_id", receiverId.value)
          .maybeSingle();

      if (row == null) return;

      battery.value = (row["battery_level"] as num?)?.toInt() ?? 0;
      fitbitConnected.value = row["fitbit_connected"] == true;
      isCharging.value = row["charging"] == true;
    } catch (e) {
      debugPrint("fetchDeviceStatus error: $e");
    }
  }





   
  // LOAD RECEIVER LINK
   
  Future<void> loadReceiver() async {
    debugPrint("🔗 loadReceiver started");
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

      final link = await supabase
          .from("care_links")
          .select("receiver_id")
          .eq("caregiver_id", uid)
          .maybeSingle();

      if (link == null || link["receiver_id"] == null) {
        name.value = "No Care Receiver Linked";
        receiverId.value = "";
        isMapReady.value = true;
        isLoading.value = false;
        return;
      }

      receiverId.value = link["receiver_id"];


      Get.find<NavController>().linkedReceiverId.value = receiverId.value;
      await Get.find<EventsController>()
          .loadEventsForReceiver(receiverId.value);

      debugPrint("🧑‍🦳 Receiver ID linked: ${receiverId.value}");


      await Future.wait([
        fetchReceiverProfile(),
        fetchReceiverMood(),
        fetchDeviceStatus(),
        fetchLatestLocation(),
        fetchLatestVitals(),
        fetchLatestSteps(),
        fetchUnhandledSOS(),
      ]);

      // Always attach realtime subscriptions even if a non-critical fetch had an error.
      subscribeToSOS();
      subscribeToStepsRealtime();
      subscribeToLocationRealtime();
      subscribeToVitalsRealtime();
      subscribeToMoodRealtime();
      _startVitalsFreshnessTimer();
    } catch (e) {
      name.value = "Error loading receiver";
      debugPrint("ERROR: $e");
    }

    isMapReady.value = true;
    isLoading.value = false;
  }

   
  // FETCH PROFILE
   
  Future<void> fetchReceiverProfile() async {
    if (receiverId.value.isEmpty) return;

    final userRepo = Get.isRegistered<UserRepository>()
        ? Get.find<UserRepository>()
        : UserRepository();

    final user = await userRepo.getLinkedPartnerProfile(receiverId.value);

    name.value = user?.fullName ?? "Unknown Receiver";
    profileUrl.value = user?.profileImage ?? "";
  }

   
  // FETCH LATEST LOCATION
   
  // Replace existing fetchLatestLocation() with this
  Future<void> fetchLatestLocation() async {
    if (receiverId.value.isEmpty) {
      if (kDebugMode) debugPrint("fetchLatestLocation: receiverId empty");
      return;
    }

    try {
      final row = await supabase
          .from('user_locations')
          .select('latitude, longitude, updated_at')
          .eq('user_id', receiverId.value)
          .order('updated_at', ascending: false)
          .limit(1)
          .maybeSingle();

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
        lastLocationUpdate.value = DateTime.parse(updated).toLocal();
        lastLocationRefresh.value = _formatTimeAgo(updated);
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
        lastLocationRefresh.value = _formatTimeAgo(update.rawUpdatedAt);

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
    if (receiverId.value.isEmpty) {
      debugPrint("fetchLatestVitals: NO RECEIVER ID");
      return;
    }

    final cacheKey = CacheService.userKey(receiverId.value, 'vitals');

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
            .eq("user_id", receiverId.value)
            .eq("type", "heart_rate")
            .order("timestamp", ascending: false)
            .limit(1),
        supabase
            .from("health_vitals")
            .select()
            .eq("user_id", receiverId.value)
            .eq("type", "oxygen")
            .order("timestamp", ascending: false)
            .limit(1),
        supabase
            .from("health_vitals")
            .select()
            .eq("user_id", receiverId.value)
            .eq("type", "fall_detected")
            .order("timestamp", ascending: false)
            .limit(1),
      ]);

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
        }
      },
    );
  }

  void subscribeToMoodRealtime() {
    if (receiverId.value.isEmpty) return;

    if (moodChannel != null) {
      try {
        moodChannel!.unsubscribe();
        supabase.removeChannel(moodChannel!);
      } catch (_) {}
      moodChannel = null;
    }

    moodChannel = supabase.channel("mood_${receiverId.value}")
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
          if (isClosed) return;
          final record = payload.newRecord;
          final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
          if (record['mood_date']?.toString() == today &&
              record['mood'] != null) {
            receiverMood.value = record['mood'].toString();
            moodAvailable.value = true;
          }
        },
      )
      ..subscribe();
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
    if (receiverId.value.isEmpty) return;

    if (vitalsChannel != null) {
      try {
        vitalsChannel!.unsubscribe();
        supabase.removeChannel(vitalsChannel!);
      } catch (_) {}
      vitalsChannel = null;
    }

    vitalsChannel = supabase.channel("vitals_${receiverId.value}");

    vitalsChannel!
        .onPostgresChanges(
      event: PostgresChangeEvent.insert,
      schema: "public",
      table: "health_vitals",
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: "user_id",
        value: receiverId.value,
      ),
      callback: (payload) {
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
    ).subscribe();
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
 
  String _formatTimeAgo(String timestamp) {
    try {
      final local = DateTime.parse(timestamp).toLocal();
      final diff = DateTime.now().difference(local);

      if (diff.inMinutes < 1) return "Just now";
      if (diff.inHours < 1) return "${diff.inMinutes}m ago";
      if (diff.inDays < 1) return "${diff.inHours}h ago";
      return "${diff.inDays}d ago";
    } catch (e) {
      return timestamp;
    }
  }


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
    if (receiverId.value.isEmpty) return;

    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final cacheKey = CacheService.userKey(receiverId.value, 'steps:$today');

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
          .eq("user_id", receiverId.value)
          .eq("date", today)
          .maybeSingle();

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
    if (receiverId.value.isEmpty) return;

    if (stepsChannel != null) {
      try {
        stepsChannel!.unsubscribe();
        supabase.removeChannel(stepsChannel!);
      } catch (_) {}
      stepsChannel = null;
    }

    stepsChannel = supabase.channel("steps_${receiverId.value}");

    stepsChannel!.onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: "public",
      table: "steps_data",
      filter: PostgresChangeFilter(
        type: PostgresChangeFilterType.eq,
        column: "user_id",
        value: receiverId.value,
      ),
      callback: (payload) {
        final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
        final rowDate = payload.newRecord["date"]?.toString();
        if (rowDate != null && rowDate != today) return;
        final newSteps = payload.newRecord["steps"];
        if (newSteps != null) {
          steps.value = newSteps.toString();
        }
      },
    ).subscribe();
  }

// sos implementation

  Future<void> fetchUnhandledSOS() async {
    if (receiverId.value.isEmpty) return;
    try {
      final row = await supabase
          .from('sos_alerts')
          .select()
          .eq('user_id', receiverId.value)
          .eq('handled', false)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();

      if (row != null) {
        final alertId = row['id']?.toString();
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
          .eq('id', alertId);
    } catch (e) {
      debugPrint("⚠️ acknowledgeSOS DB update error: $e");
    }
  }

  void subscribeToSOS() {
    if (receiverId.value.isEmpty) {
      debugPrint("🚨 SOS subscribe skipped: receiverId empty");
      return;
    }

    debugPrint("🚨 Subscribing to SOS for receiver ${receiverId.value}");

    if (sosChannel != null) {
      try {
        sosChannel!.unsubscribe();
        supabase.removeChannel(sosChannel!);
      } catch (_) {}
      sosChannel = null;
    }

    sosChannel = supabase.channel('sos_${receiverId.value}');

    sosChannel!
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'sos_alerts',
          filter: PostgresChangeFilter(
            column: 'user_id',
            value: receiverId.value,
            type: PostgresChangeFilterType.eq,
          ),
          callback: (payload) {
            debugPrint("🚨 SOS PAYLOAD RECEIVED: ${payload.newRecord}");
            _activeSosAlertId = payload.newRecord['id']?.toString();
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
            value: receiverId.value,
            type: PostgresChangeFilterType.eq,
          ),
          callback: (payload) {
            final handled = payload.newRecord['handled'] == true;
            final updatedId = payload.newRecord['id']?.toString();
            if (handled && updatedId == _activeSosAlertId) {
              _activeSosAlertId = null;
              unawaited(EmergencyAlertService.stop());
            }
          },
        )
        .subscribe();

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
