import 'dart:async';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../app/utils/app_snackbar.dart';
import '../../../core/services/adaptive_location_policy.dart';
import '../../../core/services/fcm_service.dart';
import '../../../core/services/location_freshness_helper.dart';
import '../../../core/services/location_realtime_manager.dart';
import '../../../core/services/location_service.dart';
import '../../dashboard/controllers/nav_controller.dart';
import '../widgets/map_markers.dart';

export '../../../core/services/location_freshness_helper.dart'
    show LocationFreshness;

enum SafeZoneStatus {
  none,
  inside,
  outside,
  returned,
}

enum ReceiverLocationCheckResult {
  valid,
  unavailable,
  invalid,
  outdated,
}

enum LocationRefreshOutcome {
  fetchedFresh,
  fetchedStale,
  fetchedOutdated,
  fetchedUnknownAge,
  notFound,
  invalid,
  error,
}

typedef LocationRefreshFeedback = ({
  String title,
  String message,
  bool isSuccess,
  bool isWarning,
  bool isError,
});

class LocationController extends GetxController {
  static const int minSafeRadius = 100;
  static const int maxSafeRadius = 5000;
  static const int defaultSafeRadius = 300;
  static const Duration receiverLocationWarningThreshold =
      LocationFreshnessHelper.warningThreshold;
  static const Duration receiverLocationStaleThreshold =
      LocationFreshnessHelper.staleThreshold;

  /// Classifies point age into fresh (<=15m), stale (15m..60m), or outdated (>=60m).
  static LocationFreshness computeLocationFreshness(
    DateTime? updatedAt,
    DateTime now,
  ) =>
      LocationFreshnessHelper.computeFreshness(updatedAt, now);

  /// Formats a human-readable relative age without an "Updated " prefix.
  static String formatRelativeAge(DateTime updatedAt, DateTime now) =>
      LocationFreshnessHelper.formatRelativeAge(updatedAt, now);

  /// Maps a fetched timestamp to a refresh outcome classification.
  static LocationRefreshOutcome classifyFetchedTimestamp(
    DateTime? updatedAt,
    DateTime now,
  ) {
    switch (computeLocationFreshness(updatedAt, now)) {
      case LocationFreshness.fresh:
        return LocationRefreshOutcome.fetchedFresh;
      case LocationFreshness.stale:
        return LocationRefreshOutcome.fetchedStale;
      case LocationFreshness.outdated:
        return LocationRefreshOutcome.fetchedOutdated;
      case LocationFreshness.unknown:
        return LocationRefreshOutcome.fetchedUnknownAge;
    }
  }

  /// Builds user-facing status feedback for manual location refreshes.
  static LocationRefreshFeedback buildRefreshFeedback(
    LocationRefreshOutcome outcome, {
    DateTime? updatedAt,
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final age = updatedAt != null ? formatRelativeAge(updatedAt, refNow) : null;

    switch (outcome) {
      case LocationRefreshOutcome.fetchedFresh:
        return (
          title: 'Location Fetched',
          message: age != null
              ? 'Showing latest location ($age).'
              : 'Showing latest receiver location.',
          isSuccess: true,
          isWarning: false,
          isError: false,
        );
      case LocationRefreshOutcome.fetchedStale:
        return (
          title: 'Location Stale',
          message: age != null
              ? 'Fetched last known location ($age). Waiting for a newer update.'
              : 'Fetched last known location. Waiting for a newer update.',
          isSuccess: false,
          isWarning: true,
          isError: false,
        );
      case LocationRefreshOutcome.fetchedOutdated:
        return (
          title: 'Location Outdated',
          message: age != null
              ? 'Fetched last known location ($age). Receiver may not have a fresh GPS fix.'
              : 'Fetched last known location, but it is outdated.',
          isSuccess: false,
          isWarning: false,
          isError: true,
        );
      case LocationRefreshOutcome.fetchedUnknownAge:
        return (
          title: 'Location Fetched',
          message: 'Latest receiver coordinates loaded.',
          isSuccess: true,
          isWarning: false,
          isError: false,
        );
      case LocationRefreshOutcome.notFound:
        return (
          title: 'Location Not Fetched',
          message: 'The receiver may not be sharing their location right now.',
          isSuccess: false,
          isWarning: true,
          isError: false,
        );
      case LocationRefreshOutcome.invalid:
        return (
          title: 'Location Not Fetched',
          message: 'Received invalid coordinates from the receiver device.',
          isSuccess: false,
          isWarning: true,
          isError: false,
        );
      case LocationRefreshOutcome.error:
        return (
          title: 'Location Not Fetched',
          message: 'Could not fetch the receiver\'s latest location.',
          isSuccess: false,
          isWarning: false,
          isError: true,
        );
    }
  }

  static final Set<String> activeTags = <String>{};

  final String linkedUserId;
  final SupabaseClient? _supabase;
  SupabaseClient get supabase => _supabase ?? Supabase.instance.client;

  LocationController({
    required this.linkedUserId,
    SupabaseClient? supabase,
  }) : _supabase = supabase;

  final LocationService _locationService = LocationService();

  // Google map controller
  GoogleMapController? gmapController;

  // Observables
  final Rx<LatLng?> receiverLocation = Rx<LatLng?>(null);
  final Rx<DateTime?> lastUpdatedAt = Rx<DateTime?>(null);
  final isLoading = true.obs;
  final isRefreshingLocation = false.obs;
  final RxString timeAgo = ''.obs;
  final Rx<LocationFreshness> locationFreshness = LocationFreshness.unknown.obs;

  // Geofence properties
  final Rx<LatLng?> safeCenter = Rx<LatLng?>(null);
  final RxInt safeRadius = defaultSafeRadius.obs; // meters
  final RxBool geofenceActive = false.obs;
  final RxBool geofenceTriggered = false.obs;

  // Refined Safe Zone UX state
  final Rx<LatLng?> pendingCenter = Rx<LatLng?>(null);
  final RxInt pendingRadius = defaultSafeRadius.obs;
  final RxBool isSavingGeofence = false.obs;
  final RxBool isRemovingGeofence = false.obs;
  final RxBool isLaunchingDirections = false.obs;
  final Rx<SafeZoneStatus> safeZoneStatus = SafeZoneStatus.none.obs;
  final RxnDouble distanceFromCenterMeters = RxnDouble();
  final RxBool pendingUsesReceiverLocation = false.obs;
  final RxBool customMarkersReady = false.obs;

  bool _wasOutsideSafeZone = false;

  Timer? _timer;
  VoidCallback? _unsubscribeLocation;
  Timer? _pollTimer;
  Worker? _navWorker;
  DateTime? _lastCameraMoveAt;
  DateTime? _lastBroadcastReceivedAt;
  LatLng? _lastCameraTarget;

  static const Duration broadcastFreshFallbackWindow = Duration(seconds: 150);

  /// Pure helper deciding whether the 120s `user_locations` DB poll should run.
  /// Suppresses redundant polls while Realtime Broadcast delivered a recent update.
  @visibleForTesting
  static bool shouldPollLocationFallback({
    required DateTime? lastBroadcastAt,
    required bool isChannelHealthy,
    required DateTime now,
    Duration freshWindow = broadcastFreshFallbackWindow,
  }) {
    if (!isChannelHealthy || lastBroadcastAt == null) return true;
    return now.difference(lastBroadcastAt) > freshWindow;
  }

  /// Validates that [coord] is finite, within geographic bounds, and not (0, 0).
  static bool isValidCoordinate(LatLng? coord) {
    if (coord == null) return false;
    final lat = coord.latitude;
    final lng = coord.longitude;
    if (!lat.isFinite || !lng.isFinite) return false;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return false;
    if (lat == 0.0 && lng == 0.0) return false;
    return true;
  }

  /// Pure helper for computing geofence status from real state transitions.
  static ({
    SafeZoneStatus status,
    bool triggered,
    bool wasOutside,
    double? distanceMeters,
  }) evaluateGeofenceState({
    required bool isActive,
    required LatLng? center,
    required int radiusMeters,
    required LatLng? receiver,
    required bool previouslyOutside,
    required SafeZoneStatus currentStatus,
  }) {
    if (!isActive || center == null) {
      return (
        status: SafeZoneStatus.none,
        triggered: false,
        wasOutside: false,
        distanceMeters: null,
      );
    }

    if (!isValidCoordinate(receiver)) {
      return (
        status: SafeZoneStatus.inside,
        triggered: false,
        wasOutside: previouslyOutside,
        distanceMeters: null,
      );
    }

    final dist = Geolocator.distanceBetween(
      center.latitude,
      center.longitude,
      receiver!.latitude,
      receiver.longitude,
    );

    if (dist > radiusMeters) {
      return (
        status: SafeZoneStatus.outside,
        triggered: true,
        wasOutside: true,
        distanceMeters: dist,
      );
    }

    if (previouslyOutside) {
      return (
        status: SafeZoneStatus.returned,
        triggered: false,
        wasOutside: false,
        distanceMeters: dist,
      );
    }

    return (
      status: currentStatus == SafeZoneStatus.returned
          ? SafeZoneStatus.returned
          : SafeZoneStatus.inside,
      triggered: false,
      wasOutside: false,
      distanceMeters: dist,
    );
  }

  /// Builds the Google Maps directions URI for a valid destination.
  static Uri buildDirectionsUri(LatLng destination) {
    final lat = destination.latitude.toStringAsFixed(6);
    final lng = destination.longitude.toStringAsFixed(6);
    return Uri.parse(
      'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng&travelmode=driving',
    );
  }

  /// Formats coordinates cleanly for UI display (e.g., `28.6139° N, 77.2090° E`).
  static String formatCoordinates(LatLng coord) {
    final latDir = coord.latitude >= 0 ? 'N' : 'S';
    final lngDir = coord.longitude >= 0 ? 'E' : 'W';
    final lat = coord.latitude.abs().toStringAsFixed(4);
    final lng = coord.longitude.abs().toStringAsFixed(4);
    return '$lat° $latDir, $lng° $lngDir';
  }

  /// Formats distance in meters or kilometers for at-a-glance readability.
  static String formatDistance(double meters) {
    if (meters < 1000) {
      return '${meters.round()} m';
    }
    return '${(meters / 1000).toStringAsFixed(meters < 10000 ? 1 : 0)} km';
  }

  bool get hasValidReceiverLocation => isValidCoordinate(receiverLocation.value);

  bool get isReceiverLocationOutdated {
    final updated = lastUpdatedAt.value;
    if (updated == null) return false;
    return DateTime.now().difference(updated) >= receiverLocationStaleThreshold;
  }

  ReceiverLocationCheckResult checkReceiverLocationForSafeZone() {
    final loc = receiverLocation.value;
    if (loc == null) return ReceiverLocationCheckResult.unavailable;
    if (!isValidCoordinate(loc)) return ReceiverLocationCheckResult.invalid;
    if (isReceiverLocationOutdated) return ReceiverLocationCheckResult.outdated;
    return ReceiverLocationCheckResult.valid;
  }

  @override
  void onInit() {
    super.onInit();
    if (linkedUserId.isNotEmpty) activeTags.add(linkedUserId);
    _initCustomMarkers();
    fetchAll();
    _subscribeToBroadcast();
    _setupNavListener();
  }

  Future<void> _initCustomMarkers() async {
    await ElderCareMapMarkers.ensureInitialized();
    if (!isClosed) {
      customMarkersReady.value = true;
    }
  }

  void _setupNavListener() {
    _navWorker?.dispose();
    if (Get.isRegistered<NavController>()) {
      final nav = Get.find<NavController>();
      if (nav.selectedIndex.value == 2) {
        resumePolling();
      } else {
        pausePolling();
      }

      _navWorker = ever<int>(nav.selectedIndex, (index) {
        if (index == 2) {
          resumePolling();
        } else {
          pausePolling();
        }
      });
    } else {
      resumePolling();
    }
  }

  void pausePolling() {
    debugPrint("⏸️ [LocationController] Pausing 120s polling timer and timeAgo ticker");
    _pollTimer?.cancel();
    _pollTimer = null;
    _timer?.cancel();
    _timer = null;
  }

  void resumePolling() {
    if (isClosed) return;
    debugPrint("▶️ [LocationController] Resuming 120s fallback polling timer and timeAgo ticker");
    _pollTimer?.cancel();
    final now = DateTime.now();
    if (shouldPollLocationFallback(
      lastBroadcastAt: _lastBroadcastReceivedAt,
      isChannelHealthy: LocationRealtimeManager.instance.hasRecentBroadcast(
        linkedUserId,
        now: now,
      ),
      now: now,
    )) {
      fetchLocation();
    }
    _pollTimer = Timer.periodic(
      const Duration(seconds: 120),
      (_) {
        final tickNow = DateTime.now();
        if (shouldPollLocationFallback(
          lastBroadcastAt: _lastBroadcastReceivedAt,
          isChannelHealthy: LocationRealtimeManager.instance.hasRecentBroadcast(
            linkedUserId,
            now: tickNow,
          ),
          now: tickNow,
        )) {
          fetchLocation();
        } else {
          debugPrint("⏭️ [LocationController] Skipping 120s DB poll (Broadcast is fresh)");
        }
      },
    );
    _startTimeAgoTimer();
    _updateTimeAgo();
  }

  bool get _isLocationTabVisible {
    if (!Get.isRegistered<NavController>()) return true;
    return Get.find<NavController>().selectedIndex.value == 2;
  }

  void _animateCameraTo(LatLng target, {double? zoom, bool force = false}) {
    if (gmapController == null) return;
    if (!force && !_isLocationTabVisible) return;
    if (!force && pendingCenter.value != null) return;

    final now = DateTime.now();
    if (!force && _lastCameraMoveAt != null && now.difference(_lastCameraMoveAt!).inSeconds < 2) {
      return;
    }
    if (!force && _lastCameraTarget != null) {
      final moved = Geolocator.distanceBetween(
        _lastCameraTarget!.latitude,
        _lastCameraTarget!.longitude,
        target.latitude,
        target.longitude,
      );
      if (moved < 10.0) return;
    }

    _lastCameraMoveAt = now;
    _lastCameraTarget = target;
    try {
      gmapController!.animateCamera(
        zoom != null
            ? CameraUpdate.newLatLngZoom(target, zoom)
            : CameraUpdate.newLatLng(target),
      );
    } catch (_) {}
  }

  void onMapDisposed() {
    gmapController = null;
  }

  void _subscribeToBroadcast() {
    if (linkedUserId.isEmpty) return;
    _cleanupTrackingChannel();

    _unsubscribeLocation = LocationRealtimeManager.instance.subscribe(
      linkedUserId,
      (update) {
        if (isClosed) return;
        final candidate = LatLng(update.latitude, update.longitude);
        if (!isValidCoordinate(candidate)) return;
        _lastBroadcastReceivedAt = DateTime.now();
        receiverLocation.value = candidate;
        lastUpdatedAt.value = update.updatedAt;
        _updateTimeAgo();
        _animateCameraTo(candidate);
        _checkGeofence();
      },
    );
  }

  void _cleanupTrackingChannel() {
    _unsubscribeLocation?.call();
    _unsubscribeLocation = null;
  }

  @override
  void onClose() {
    activeTags.remove(linkedUserId);
    _navWorker?.dispose();
    _timer?.cancel();
    pausePolling();
    _cleanupTrackingChannel();
    super.onClose();
  }

  void _startTimeAgoTimer() {
    if (_timer != null && _timer!.isActive) return;
    _timer = Timer.periodic(const Duration(minutes: 1), (timer) {
      if (isClosed) {
        timer.cancel();
        return;
      }
      _updateTimeAgo();
    });
  }

  void _updateTimeAgo() {
    if (lastUpdatedAt.value == null) {
      timeAgo.value = '';
      locationFreshness.value = LocationFreshness.unknown;
      return;
    }
    final now = DateTime.now();
    locationFreshness.value = computeLocationFreshness(lastUpdatedAt.value, now);
    timeAgo.value = LocationFreshnessHelper.formatUpdatedLabel(
      lastUpdatedAt.value,
      now,
    );
  }

  /// Displays a non-intrusive status banner above the bottom controls.
  void showStatusMessage(
    String title,
    String message, {
    bool isError = false,
    bool isWarning = false,
    bool isSuccess = false,
  }) {
    if (isClosed || Get.context == null) return;
    final Color bgColor;
    final Color fgColor;
    final IconData icon;

    if (isError) {
      bgColor = const Color(0xFFFEF2F2);
      fgColor = const Color(0xFFB91C1C);
      icon = Icons.error_outline_rounded;
    } else if (isWarning) {
      bgColor = const Color(0xFFFFF7ED);
      fgColor = const Color(0xFFB45309);
      icon = Icons.warning_amber_rounded;
    } else if (isSuccess) {
      bgColor = const Color(0xFFEDF7F4);
      fgColor = const Color(0xFF216E5D);
      icon = Icons.check_circle_outline_rounded;
    } else {
      bgColor = Colors.white;
      fgColor = const Color(0xFF2A2E43);
      icon = Icons.info_outline_rounded;
    }

    AppSnackbar.show(
      title,
      message,
      snackPosition: SnackPosition.TOP,
      borderRadius: 16,
      backgroundColor: bgColor,
      colorText: fgColor,
      icon: Icon(icon, color: fgColor, size: 22),
      duration: const Duration(seconds: 3),
    );
  }

  /// Call when map is created
  void onMapCreated(GoogleMapController controller) {
    gmapController = controller;
    if (receiverLocation.value != null) {
      _animateCameraTo(receiverLocation.value!, zoom: 15.0, force: true);
    }
  }

  /// Fetch both location and existing geofence
  Future<void> fetchAll() async {
    isLoading.value = true;
    await Future.wait([fetchLocation(), fetchGeofence()]);
    isLoading.value = false;
  }

  Future<LocationRefreshOutcome> fetchLocation({bool isRefresh = false}) async {
    if (isRefresh && isRefreshingLocation.value) {
      return classifyFetchedTimestamp(lastUpdatedAt.value, DateTime.now());
    }
    if (isRefresh) {
      isRefreshingLocation.value = true;
    }

    LocationRefreshOutcome outcome = LocationRefreshOutcome.notFound;
    DateTime? fetchedTimestamp;

    try {
      debugPrint("📡 Fetching location for linkedUserId: $linkedUserId");
      final data = await _locationService.getLocationOfLinkedUser(linkedUserId);
      if (isClosed) return outcome;

      if (data != null && data['latitude'] != null && data['longitude'] != null) {
        final lat = (data['latitude'] as num).toDouble();
        final lng = (data['longitude'] as num).toDouble();
        final candidate = LatLng(lat, lng);
        if (!isValidCoordinate(candidate)) {
          outcome = LocationRefreshOutcome.invalid;
          return outcome;
        }
        receiverLocation.value = candidate;
        if (data['updated_at'] != null) {
          final raw = data['updated_at']?.toString();
          if (raw != null && raw.isNotEmpty) {
            debugPrint("🕒 RAW updated_at from DB: $raw");
            final localTime = AdaptiveLocationPolicy.parseServerTimestampToLocal(raw);
            if (localTime != null) {
              debugPrint("🕒 Parsed local time: $localTime");
              lastUpdatedAt.value = localTime;
              fetchedTimestamp = localTime;
              _updateTimeAgo();
            }
          }
        } else {
          fetchedTimestamp = lastUpdatedAt.value;
        }

        // Center map only when this tab is visible and movement is meaningful.
        _animateCameraTo(candidate);

        _checkGeofence();
        outcome = classifyFetchedTimestamp(fetchedTimestamp, DateTime.now());
        return outcome;
      } else {
        outcome = LocationRefreshOutcome.notFound;
        return outcome;
      }
    } catch (e) {
      debugPrint('[LocationController] fetchLocation error: $e');
      outcome = LocationRefreshOutcome.error;
      return outcome;
    } finally {
      if (isRefresh && !isClosed) {
        isRefreshingLocation.value = false;
        final feedback = buildRefreshFeedback(
          outcome,
          updatedAt: fetchedTimestamp,
        );
        showStatusMessage(
          feedback.title,
          feedback.message,
          isSuccess: feedback.isSuccess,
          isWarning: feedback.isWarning,
          isError: feedback.isError,
        );
      }
    }
  }

  Future<void> fetchGeofence() async {
    try {
      final g = await _locationService.fetchGeofence(linkedUserId);
      if (isClosed) return;

      if (g != null && g['latitude'] != null && g['longitude'] != null) {
        final center = LatLng(
          (g['latitude'] as num).toDouble(),
          (g['longitude'] as num).toDouble(),
        );
        if (!isValidCoordinate(center)) {
          safeCenter.value = null;
          geofenceActive.value = false;
          _checkGeofence();
          return;
        }
        safeCenter.value = center;
        safeRadius.value =
            ((g['radius'] as num?)?.toInt() ?? defaultSafeRadius)
                .clamp(minSafeRadius, maxSafeRadius);
        geofenceActive.value = true;
      } else {
        safeCenter.value = null;
        geofenceActive.value = false;
      }
      _checkGeofence();
    } catch (e) {
      debugPrint('[LocationController] fetchGeofence error: $e');
    }
  }

  void selectPendingCenter(
    LatLng center, {
    bool fromReceiverLocation = false,
  }) {
    if (!isValidCoordinate(center)) return;
    pendingCenter.value = center;
    pendingRadius.value = geofenceActive.value
        ? safeRadius.value.clamp(minSafeRadius, maxSafeRadius)
        : defaultSafeRadius;
    pendingUsesReceiverLocation.value = fromReceiverLocation;
  }

  void setPendingRadius(int radius) {
    pendingRadius.value = radius.clamp(minSafeRadius, maxSafeRadius);
  }

  void clearPendingCenter() {
    pendingCenter.value = null;
    pendingUsesReceiverLocation.value = false;
  }

  Future<bool> saveGeofence(LatLng center, int radius) async {
    if (isSavingGeofence.value) return false;
    if (!isValidCoordinate(center)) {
      showStatusMessage(
        'Invalid Location',
        'Please choose a valid area on the map.',
        isWarning: true,
      );
      return false;
    }

    final clampedRadius = radius.clamp(minSafeRadius, maxSafeRadius);
    final wasActive = geofenceActive.value;
    isSavingGeofence.value = true;

    try {
      final savedId = await _locationService.saveGeofence(
        linkedUserId,
        center.latitude,
        center.longitude,
        clampedRadius,
      );
      if (isClosed) return false;

      if (savedId != null && savedId.isNotEmpty) {
        safeCenter.value = center;
        safeRadius.value = clampedRadius;
        geofenceActive.value = true;
        pendingCenter.value = null;
        pendingUsesReceiverLocation.value = false;
        _wasOutsideSafeZone = false;
        safeZoneStatus.value = SafeZoneStatus.inside;
        _checkGeofence();
        unawaited(_notifyReceiverGeofenceSync(savedId, center, clampedRadius));
        showStatusMessage(
          wasActive ? 'Safe Zone Updated' : 'Safe Zone Active',
          wasActive
              ? 'The Safe Zone area has been updated.'
              : 'You\'ll be notified if the receiver leaves this area.',
          isSuccess: true,
        );
        return true;
      } else {
        showStatusMessage(
          'Could Not Save',
          'Please check your connection and try again.',
          isError: true,
        );
        return false;
      }
    } catch (e) {
      debugPrint('[LocationController] saveGeofence error: $e');
      showStatusMessage(
        'Could Not Save',
        'An unexpected error occurred while saving the Safe Zone.',
        isError: true,
      );
      return false;
    } finally {
      if (!isClosed) {
        isSavingGeofence.value = false;
      }
    }
  }

  Future<bool> removeGeofence() async {
    if (isRemovingGeofence.value) return false;
    isRemovingGeofence.value = true;

    try {
      final ok = await _locationService.removeGeofence(linkedUserId);
      if (isClosed) return false;

      if (ok) {
        safeCenter.value = null;
        safeRadius.value = defaultSafeRadius;
        geofenceActive.value = false;
        geofenceTriggered.value = false;
        pendingCenter.value = null;
        pendingUsesReceiverLocation.value = false;
        _wasOutsideSafeZone = false;
        safeZoneStatus.value = SafeZoneStatus.none;
        distanceFromCenterMeters.value = null;
        unawaited(_notifyReceiverGeofenceRemove());
        showStatusMessage(
          'Safe Zone Removed',
          'Tap on the map anytime to set a new Safe Zone.',
          isSuccess: true,
        );
        return true;
      } else {
        showStatusMessage(
          'Could Not Remove',
          'Please check your connection and try again.',
          isError: true,
        );
        return false;
      }
    } catch (e) {
      debugPrint('[LocationController] removeGeofence error: $e');
      showStatusMessage(
        'Could Not Remove',
        'An unexpected error occurred while removing the Safe Zone.',
        isError: true,
      );
      return false;
    } finally {
      if (!isClosed) {
        isRemovingGeofence.value = false;
      }
    }
  }

  void _checkGeofence() {
    final result = evaluateGeofenceState(
      isActive: geofenceActive.value,
      center: safeCenter.value,
      radiusMeters: safeRadius.value,
      receiver: receiverLocation.value,
      previouslyOutside: _wasOutsideSafeZone,
      currentStatus: safeZoneStatus.value,
    );

    _wasOutsideSafeZone = result.wasOutside;
    geofenceTriggered.value = result.triggered;
    safeZoneStatus.value = result.status;
    distanceFromCenterMeters.value = result.distanceMeters;
  }

  /// Opens Google Maps directions externally with the receiver's coordinates.
  Future<void> openDirectionsToReceiver() async {
    if (isLaunchingDirections.value) return;

    final loc = receiverLocation.value;
    if (loc == null) {
      showStatusMessage(
        'Location Unavailable',
        'Waiting for the receiver\'s location before opening directions.',
        isWarning: true,
      );
      return;
    }

    if (!isValidCoordinate(loc)) {
      showStatusMessage(
        'Invalid Location',
        'The receiver\'s current coordinates are unavailable or invalid.',
        isWarning: true,
      );
      return;
    }

    isLaunchingDirections.value = true;
    final uri = buildDirectionsUri(loc);

    try {
      bool launched = false;
      try {
        launched = await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
      } catch (e) {
        debugPrint('[LocationController] externalApplication launch failed: $e');
        launched = false;
      }

      if (!launched) {
        launched = await launchUrl(
          uri,
          mode: LaunchMode.platformDefault,
        );
      }

      if (!launched && !isClosed) {
        showStatusMessage(
          'Could Not Open Maps',
          'Unable to launch Google Maps or a browser on this device.',
          isError: true,
        );
      }
    } catch (e) {
      debugPrint('[LocationController] openDirectionsToReceiver error: $e');
      if (!isClosed) {
        showStatusMessage(
          'Directions Failed',
          'Could not open Google Maps directions right now.',
          isError: true,
        );
      }
    } finally {
      if (!isClosed) {
        isLaunchingDirections.value = false;
      }
    }
  }

  Future<void> _notifyReceiverGeofenceSync(
    String geofenceId,
    LatLng center,
    int radius,
  ) async {
    try {
      final caregiverId = supabase.auth.currentUser?.id;
      await FcmService.sendGeofenceSync(
        receiverId: linkedUserId,
        geofenceId: geofenceId,
        latitude: center.latitude,
        longitude: center.longitude,
        radius: radius,
        caregiverId: caregiverId,
      );
    } catch (e) {
      debugPrint('[LocationController] Failed to push geofence sync FCM: $e');
    }
  }

  Future<void> _notifyReceiverGeofenceRemove() async {
    try {
      await FcmService.sendGeofenceRemove(receiverId: linkedUserId);
    } catch (e) {
      debugPrint('[LocationController] Failed to push geofence remove FCM: $e');
    }
  }

  /// Utility: set safe center to current receiver location (for easy set)
  void setSafeCenterToReceiver() {
    if (hasValidReceiverLocation) {
      selectPendingCenter(receiverLocation.value!, fromReceiverLocation: true);
    }
  }
}


