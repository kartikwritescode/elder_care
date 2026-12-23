import 'package:geolocator/geolocator.dart';

/// Movement-aware GPS tracking modes for the care receiver device.
enum TrackingMode {
  /// Stationary inside Safe Zone: low-power heartbeat (native geofence guards exits).
  stationary,

  /// Moving inside Safe Zone: balanced location updates.
  moving,

  /// Outside Safe Zone: escalated high-accuracy tracking until returned.
  breach,
}

/// Configurable thresholds for adaptive GPS tracking and Postgres write throttling.
class AdaptiveTrackingConfig {
  /// Minimum displacement (meters) considered meaningful movement.
  final double movementThresholdMeters;

  /// Consecutive low-displacement readings before entering [TrackingMode.stationary].
  final int stationaryReadingsRequired;

  /// Heartbeat interval while stationary inside Safe Zone.
  final Duration stationaryInterval;

  /// Interval while moving inside Safe Zone.
  final Duration movingInterval;

  /// Escalated interval while outside Safe Zone.
  final Duration breachInterval;

  /// Periodic historical Postgres backup interval (even without large displacement).
  final Duration dbBackupInterval;

  /// Distance displacement that triggers a Postgres write (subject to [dbMinWriteCooldown]).
  final double dbWriteDistanceMeters;

  /// Minimum cooldown between periodic Postgres writes to prevent spamming.
  final Duration dbMinWriteCooldown;

  /// Minimum distance to consider lifecycle flush worthwhile.
  final double dbFlushDistanceMeters;

  /// Minimum cooldown before a lifecycle flush writes to Postgres.
  final Duration dbFlushMinCooldown;

  /// Backoff duration after a failed Postgres write.
  final Duration dbFailureRetryCooldown;

  /// Bounded timeout for SOS fresh high-accuracy GPS fix.
  final Duration sosLocationTimeout;

  const AdaptiveTrackingConfig({
    this.movementThresholdMeters = 30.0,
    this.stationaryReadingsRequired = 2,
    this.stationaryInterval = const Duration(minutes: 12),
    this.movingInterval = const Duration(minutes: 2, seconds: 30),
    this.breachInterval = const Duration(seconds: 25),
    this.dbBackupInterval = const Duration(minutes: 15),
    this.dbWriteDistanceMeters = 50.0,
    this.dbMinWriteCooldown = const Duration(minutes: 2),
    this.dbFlushDistanceMeters = 25.0,
    this.dbFlushMinCooldown = const Duration(seconds: 60),
    this.dbFailureRetryCooldown = const Duration(seconds: 60),
    this.sosLocationTimeout = const Duration(seconds: 10),
  });
}

/// Pure, unit-testable helper encapsulating movement detection, adaptive intervals,
/// and redundant database-write prevention rules.
class AdaptiveLocationPolicy {
  AdaptiveLocationPolicy._();

  static const AdaptiveTrackingConfig defaultConfig = AdaptiveTrackingConfig();

  static bool isValidLatLng(double? lat, double? lng) {
    if (lat == null || lng == null) return false;
    if (!lat.isFinite || !lng.isFinite) return false;
    if (lat < -90.0 || lat > 90.0 || lng < -180.0 || lng > 180.0) return false;
    if (lat == 0.0 && lng == 0.0) return false;
    return true;
  }

  static final RegExp _tzSuffixPattern = RegExp(r'(Z|[+-]\d{2}:?\d{2})$');

  /// Safely parses ISO-8601 timestamps from Supabase/PostgREST (`Z`, `+00:00`,
  /// `+05:30`, or naive UTC without offset) into local time.
  /// Never blindly appends `'Z'` to an already-offset string (fixes `+00:00Z`).
  static DateTime? parseServerTimestampToLocal(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final normalized = _tzSuffixPattern.hasMatch(trimmed) ? trimmed : '${trimmed}Z';
    return DateTime.tryParse(normalized)?.toLocal();
  }

  /// Returns true if [fixTimestamp] is recent enough to be treated as a live fix.
  static bool isFixFresh(
    DateTime? fixTimestamp, {
    required DateTime now,
    Duration maxAge = const Duration(minutes: 5),
  }) {
    if (fixTimestamp == null) return false;
    final age = now.toUtc().difference(fixTimestamp.toUtc());
    return !age.isNegative && age <= maxAge;
  }

  static double distanceMeters(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    return Geolocator.distanceBetween(lat1, lng1, lat2, lng2);
  }

  /// Computes the next [TrackingMode] and updated stationary counter.
  static ({
    TrackingMode mode,
    int stationaryStreak,
    double? displacementMeters,
  }) evaluateTrackingMode({
    required bool isOutsideSafeZone,
    required double? previousLat,
    required double? previousLng,
    required double currentLat,
    required double currentLng,
    required int currentStationaryStreak,
    AdaptiveTrackingConfig config = defaultConfig,
  }) {
    double? displacement;
    if (isValidLatLng(previousLat, previousLng) &&
        isValidLatLng(currentLat, currentLng)) {
      displacement = distanceMeters(
        previousLat!,
        previousLng!,
        currentLat,
        currentLng,
      );
    }

    if (isOutsideSafeZone) {
      return (
        mode: TrackingMode.breach,
        stationaryStreak: 0,
        displacementMeters: displacement,
      );
    }

    if (displacement == null) {
      // First valid fix starts in balanced moving mode until stability is observed.
      return (
        mode: TrackingMode.moving,
        stationaryStreak: 0,
        displacementMeters: null,
      );
    }

    if (displacement >= config.movementThresholdMeters) {
      return (
        mode: TrackingMode.moving,
        stationaryStreak: 0,
        displacementMeters: displacement,
      );
    }

    final nextStreak = currentStationaryStreak + 1;
    final mode = nextStreak >= config.stationaryReadingsRequired
        ? TrackingMode.stationary
        : TrackingMode.moving;

    return (
      mode: mode,
      stationaryStreak: nextStreak,
      displacementMeters: displacement,
    );
  }

  static Duration intervalForMode(
    TrackingMode mode, {
    AdaptiveTrackingConfig config = defaultConfig,
  }) {
    switch (mode) {
      case TrackingMode.stationary:
        return config.stationaryInterval;
      case TrackingMode.moving:
        return config.movingInterval;
      case TrackingMode.breach:
        return config.breachInterval;
    }
  }

  static LocationAccuracy accuracyForMode(TrackingMode mode) {
    switch (mode) {
      case TrackingMode.stationary:
        // Balanced accuracy (~30-100m) avoids 500-2000m cell-tower jumps that
        // cause false Safe Zone exits while keeping battery draw low.
        return LocationAccuracy.medium;
      case TrackingMode.moving:
        return LocationAccuracy.medium;
      case TrackingMode.breach:
        return LocationAccuracy.high;
    }
  }

  /// Determines whether a location sample should be written to Postgres `user_locations`.
  /// Enforces dirty checking, distance filtering, cooldown throttling, and failure backoff.
  static bool shouldWriteLocationToDb({
    required double lat,
    required double lng,
    required double? lastDbLat,
    required double? lastDbLng,
    required DateTime? lastDbSyncAt,
    required DateTime? nextRetryAllowedAt,
    required DateTime now,
    required bool isDirty,
    required bool isLifecycleFlush,
    AdaptiveTrackingConfig config = defaultConfig,
  }) {
    if (!isValidLatLng(lat, lng)) return false;

    // Respect retry backoff after a failed write.
    if (nextRetryAllowedAt != null && now.isBefore(nextRetryAllowedAt)) {
      return false;
    }

    // Never synced before → always write initial location.
    if (lastDbSyncAt == null || !isValidLatLng(lastDbLat, lastDbLng)) {
      return true;
    }

    final elapsed = now.difference(lastDbSyncAt);
    final movedMeters = distanceMeters(lastDbLat!, lastDbLng!, lat, lng);

    if (isLifecycleFlush) {
      if (!isDirty) return false;
      if (elapsed < config.dbFlushMinCooldown) return false;
      return movedMeters >= config.dbFlushDistanceMeters ||
          elapsed >= config.dbBackupInterval;
    }

    // Periodic historical backup write (15-min default).
    if (elapsed >= config.dbBackupInterval) {
      return true;
    }

    // Meaningful displacement write (50 m default) with cooldown throttle.
    if (movedMeters >= config.dbWriteDistanceMeters &&
        elapsed >= config.dbMinWriteCooldown) {
      return true;
    }

    return false;
  }
}
