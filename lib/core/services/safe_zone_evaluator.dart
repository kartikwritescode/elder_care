import 'dart:math' as math;
import 'adaptive_location_policy.dart';

enum SafeZoneTransition {
  none,
  exit,
  enter,
}

/// Persisted state snapshot for foreground Safe Zone evaluation so process
/// restarts never emit duplicate EXIT alerts and edge jitter cannot storm.
class SafeZoneEvalState {
  final String geofenceId;
  final bool isOutside;
  final int outsideStreak;
  final int insideStreak;
  final DateTime? lastExitAlertAt;
  final DateTime? lastEnterAlertAt;

  const SafeZoneEvalState({
    required this.geofenceId,
    this.isOutside = false,
    this.outsideStreak = 0,
    this.insideStreak = 0,
    this.lastExitAlertAt,
    this.lastEnterAlertAt,
  });

  SafeZoneEvalState copyWith({
    String? geofenceId,
    bool? isOutside,
    int? outsideStreak,
    int? insideStreak,
    DateTime? lastExitAlertAt,
    DateTime? lastEnterAlertAt,
    bool clearAlerts = false,
  }) {
    return SafeZoneEvalState(
      geofenceId: geofenceId ?? this.geofenceId,
      isOutside: isOutside ?? this.isOutside,
      outsideStreak: outsideStreak ?? this.outsideStreak,
      insideStreak: insideStreak ?? this.insideStreak,
      lastExitAlertAt: clearAlerts ? null : (lastExitAlertAt ?? this.lastExitAlertAt),
      lastEnterAlertAt: clearAlerts ? null : (lastEnterAlertAt ?? this.lastEnterAlertAt),
    );
  }

  Map<String, dynamic> toJson() => {
        'geofence_id': geofenceId,
        'is_outside': isOutside,
        'outside_streak': outsideStreak,
        'inside_streak': insideStreak,
        if (lastExitAlertAt != null)
          'last_exit_alert_at': lastExitAlertAt!.toUtc().toIso8601String(),
        if (lastEnterAlertAt != null)
          'last_enter_alert_at': lastEnterAlertAt!.toUtc().toIso8601String(),
      };

  factory SafeZoneEvalState.fromJson(Map<String, dynamic> json) {
    return SafeZoneEvalState(
      geofenceId: json['geofence_id']?.toString() ?? '',
      isOutside: json['is_outside'] == true,
      outsideStreak: (json['outside_streak'] as num?)?.toInt() ?? 0,
      insideStreak: (json['inside_streak'] as num?)?.toInt() ?? 0,
      lastExitAlertAt: AdaptiveLocationPolicy.parseServerTimestampToLocal(
        json['last_exit_alert_at']?.toString(),
      ),
      lastEnterAlertAt: AdaptiveLocationPolicy.parseServerTimestampToLocal(
        json['last_enter_alert_at']?.toString(),
      ),
    );
  }
}

class SafeZoneEvalResult {
  final SafeZoneEvalState nextState;
  final SafeZoneTransition transition;
  final bool shouldNotify;
  final bool ignoredForLowAccuracy;
  final bool invalidZone;
  final double? distanceMeters;
  final double? exitThresholdMeters;
  final double? enterThresholdMeters;

  const SafeZoneEvalResult({
    required this.nextState,
    required this.transition,
    required this.shouldNotify,
    this.ignoredForLowAccuracy = false,
    this.invalidZone = false,
    this.distanceMeters,
    this.exitThresholdMeters,
    this.enterThresholdMeters,
  });
}

/// Pure Safe Zone evaluator implementing:
/// - Radius validation & clamping (50 m .. 10,000 m, rejects <= 0 / NaN / inf)
/// - Accuracy filtering (rejects fixes worse than max(100m, radius * 0.5)?)
///   Specifically: rejects fixes with accuracy > min(maxAbsoluteAccuracyMeters, max(radius * 0.5, 50m))
///   so a 500 m cell fix NEVER triggers a false exit on a 300 m (or even 1000 m) zone.
/// - Hysteresis buffer (exit beyond radius + buffer, enter inside radius - buffer)
/// - Consecutive-fix dwell confirmation (2 readings by default)
/// - Cooldown preventing bounce storms across the edge while allowing 1 exit + 1 re-entry.
class SafeZoneEvaluator {
  SafeZoneEvaluator._();

  static const int minRadiusMeters = 50;
  static const int maxRadiusMeters = 10000;
  static const double maxAbsoluteAccuracyMeters = 100.0;
  static const double minHysteresisMeters = 25.0;
  static const int defaultDwellReadings = 2;
  static const Duration bounceCooldown = Duration(minutes: 2);

  /// Returns a valid clamped radius in meters, or `null` if invalid (`<= 0`, NaN, inf).
  static int? validateRadius(num? rawRadius) {
    if (rawRadius == null) return null;
    final asDouble = rawRadius.toDouble();
    if (!asDouble.isFinite || asDouble <= 0) return null;
    return asDouble.round().clamp(minRadiusMeters, maxRadiusMeters);
  }

  /// Maximum allowed horizontal accuracy (meters) for trusting a fix against [radiusMeters].
  static double maxAcceptableAccuracy(int radiusMeters) {
    return math.min(maxAbsoluteAccuracyMeters, math.max(50.0, radiusMeters * 0.5));
  }

  static bool isAccuracyAcceptable(double? accuracyMeters, int radiusMeters) {
    if (accuracyMeters == null || !accuracyMeters.isFinite || accuracyMeters < 0) {
      return false;
    }
    return accuracyMeters <= maxAcceptableAccuracy(radiusMeters);
  }

  static SafeZoneEvalResult evaluate({
    required String geofenceId,
    required double centerLat,
    required double centerLng,
    required num? rawRadiusMeters,
    required double fixLat,
    required double fixLng,
    required double? accuracyMeters,
    required SafeZoneEvalState currentState,
    required DateTime now,
    int requiredDwellReadings = defaultDwellReadings,
    Duration minBounceCooldown = bounceCooldown,
  }) {
    final radius = validateRadius(rawRadiusMeters);
    if (!AdaptiveLocationPolicy.isValidLatLng(centerLat, centerLng) ||
        radius == null) {
      return SafeZoneEvalResult(
        nextState: currentState.copyWith(outsideStreak: 0, insideStreak: 0),
        transition: SafeZoneTransition.none,
        shouldNotify: false,
        invalidZone: true,
      );
    }

    // Reset state cleanly if the geofence boundary ID changed.
    final baseState = currentState.geofenceId == geofenceId
        ? currentState
        : SafeZoneEvalState(geofenceId: geofenceId);

    if (!AdaptiveLocationPolicy.isValidLatLng(fixLat, fixLng)) {
      return SafeZoneEvalResult(
        nextState: baseState,
        transition: SafeZoneTransition.none,
        shouldNotify: false,
      );
    }

    if (!isAccuracyAcceptable(accuracyMeters, radius)) {
      return SafeZoneEvalResult(
        nextState: baseState,
        transition: SafeZoneTransition.none,
        shouldNotify: false,
        ignoredForLowAccuracy: true,
      );
    }

    final distance = AdaptiveLocationPolicy.distanceMeters(
      centerLat,
      centerLng,
      fixLat,
      fixLng,
    );

    final acc = accuracyMeters!;
    final exitBuffer = math.max(minHysteresisMeters, math.min(acc * 0.5, 50.0));
    final exitThreshold = radius + exitBuffer;
    final enterThreshold = math.max(0.0, radius - minHysteresisMeters);

    if (!baseState.isOutside) {
      // Currently inside: check if clearly outside the exit hysteresis threshold.
      if (distance > exitThreshold) {
        final nextOutsideStreak = baseState.outsideStreak + 1;
        if (nextOutsideStreak >= requiredDwellReadings) {
          final inCooldown = baseState.lastExitAlertAt != null &&
              now.difference(baseState.lastExitAlertAt!) < minBounceCooldown;
          return SafeZoneEvalResult(
            nextState: baseState.copyWith(
              isOutside: true,
              outsideStreak: 0,
              insideStreak: 0,
              lastExitAlertAt: inCooldown ? baseState.lastExitAlertAt : now,
            ),
            transition: SafeZoneTransition.exit,
            shouldNotify: !inCooldown,
            distanceMeters: distance,
            exitThresholdMeters: exitThreshold,
            enterThresholdMeters: enterThreshold,
          );
        }

        return SafeZoneEvalResult(
          nextState: baseState.copyWith(
            outsideStreak: nextOutsideStreak,
            insideStreak: 0,
          ),
          transition: SafeZoneTransition.none,
          shouldNotify: false,
          distanceMeters: distance,
          exitThresholdMeters: exitThreshold,
          enterThresholdMeters: enterThreshold,
        );
      }

      // Inside or within hysteresis deadband -> reset outside streak.
      return SafeZoneEvalResult(
        nextState: baseState.copyWith(outsideStreak: 0, insideStreak: 0),
        transition: SafeZoneTransition.none,
        shouldNotify: false,
        distanceMeters: distance,
        exitThresholdMeters: exitThreshold,
        enterThresholdMeters: enterThreshold,
      );
    } else {
      // Currently outside: never emit another EXIT alert.
      // Only confirm re-entry when clearly inside the enter hysteresis threshold.
      if (distance <= enterThreshold) {
        final nextInsideStreak = baseState.insideStreak + 1;
        if (nextInsideStreak >= requiredDwellReadings) {
          final inCooldown = baseState.lastEnterAlertAt != null &&
              now.difference(baseState.lastEnterAlertAt!) < minBounceCooldown;
          return SafeZoneEvalResult(
            nextState: baseState.copyWith(
              isOutside: false,
              outsideStreak: 0,
              insideStreak: 0,
              lastEnterAlertAt: inCooldown ? baseState.lastEnterAlertAt : now,
            ),
            transition: SafeZoneTransition.enter,
            shouldNotify: !inCooldown,
            distanceMeters: distance,
            exitThresholdMeters: exitThreshold,
            enterThresholdMeters: enterThreshold,
          );
        }

        return SafeZoneEvalResult(
          nextState: baseState.copyWith(
            insideStreak: nextInsideStreak,
            outsideStreak: 0,
          ),
          transition: SafeZoneTransition.none,
          shouldNotify: false,
          distanceMeters: distance,
          exitThresholdMeters: exitThreshold,
          enterThresholdMeters: enterThreshold,
        );
      }

      // Still outside or in hysteresis band -> reset inside streak.
      return SafeZoneEvalResult(
        nextState: baseState.copyWith(insideStreak: 0, outsideStreak: 0),
        transition: SafeZoneTransition.none,
        shouldNotify: false,
        distanceMeters: distance,
        exitThresholdMeters: exitThreshold,
        enterThresholdMeters: enterThreshold,
      );
    }
  }
}
