import 'package:elder_care/core/services/adaptive_location_policy.dart';
import 'package:elder_care/core/services/safe_zone_evaluator.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/location_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LOC-04 / LOC-06 Timestamp parsing & freshness', () {
    test('parseServerTimestampToLocal handles Z, +00:00, +05:30, and naive UTC without throwing', () {
      final z = AdaptiveLocationPolicy.parseServerTimestampToLocal('2026-12-21T12:00:00Z');
      final plusZero = AdaptiveLocationPolicy.parseServerTimestampToLocal('2026-12-21T12:00:00+00:00');
      final ist = AdaptiveLocationPolicy.parseServerTimestampToLocal('2026-12-21T17:30:00+05:30');
      final naive = AdaptiveLocationPolicy.parseServerTimestampToLocal('2026-12-21T12:00:00');

      expect(z, isNotNull);
      expect(plusZero, isNotNull);
      expect(ist, isNotNull);
      expect(naive, isNotNull);
      expect(z!.toUtc(), plusZero!.toUtc());
      expect(z.toUtc(), ist!.toUtc());
      expect(z.toUtc(), naive!.toUtc());
      expect(AdaptiveLocationPolicy.parseServerTimestampToLocal(''), isNull);
      expect(AdaptiveLocationPolicy.parseServerTimestampToLocal(null), isNull);
    });

    test('isFixFresh distinguishes fresh vs stale cached getLastKnownPosition fixes', () {
      final now = DateTime.utc(2026, 12, 21, 12, 0);
      expect(
        AdaptiveLocationPolicy.isFixFresh(
          now.subtract(const Duration(minutes: 2)),
          now: now,
        ),
        true,
      );
      expect(
        AdaptiveLocationPolicy.isFixFresh(
          now.subtract(const Duration(minutes: 10)),
          now: now,
        ),
        false,
      );
      expect(
        AdaptiveLocationPolicy.isFixFresh(null, now: now),
        false,
      );
    });

    test('stationary tracking mode uses balanced medium accuracy (not low)', () {
      expect(
        AdaptiveLocationPolicy.accuracyForMode(TrackingMode.stationary).name,
        'medium',
      );
    });
  });

  group('LOC-05 Caregiver staleness classification & compact age formatting', () {
    final now = DateTime(2026, 12, 21, 12, 0);

    test('classifies 1m, 10m, 60m, and 24h accurately', () {
      expect(
        LocationController.computeLocationFreshness(now.subtract(const Duration(minutes: 1)), now),
        LocationFreshness.fresh,
      );
      expect(
        LocationController.computeLocationFreshness(now.subtract(const Duration(minutes: 10)), now),
        LocationFreshness.fresh,
      );
      expect(
        LocationController.computeLocationFreshness(now.subtract(const Duration(minutes: 16)), now),
        LocationFreshness.stale,
      );
      expect(
        LocationController.computeLocationFreshness(now.subtract(const Duration(minutes: 60)), now),
        LocationFreshness.outdated,
      );
      expect(
        LocationController.computeLocationFreshness(now.subtract(const Duration(hours: 24)), now),
        LocationFreshness.outdated,
      );
      expect(
        LocationController.computeLocationFreshness(null, now),
        LocationFreshness.unknown,
      );
    });

    test('formatCompactAge switches from hours to days at 24h', () {
      expect(CaregiverDashboardController.formatCompactAge(null, now), 'Sync');
      expect(
        CaregiverDashboardController.formatCompactAge(now.subtract(const Duration(seconds: 30)), now),
        'Now',
      );
      expect(
        CaregiverDashboardController.formatCompactAge(now.subtract(const Duration(minutes: 10)), now),
        '10m',
      );
      expect(
        CaregiverDashboardController.formatCompactAge(now.subtract(const Duration(minutes: 60)), now),
        '1h',
      );
      expect(
        CaregiverDashboardController.formatCompactAge(now.subtract(const Duration(hours: 24)), now),
        '1d',
      );
    });
  });

  group('GEO-01..GEO-06 SafeZoneEvaluator hardening', () {
    const centerLat = 28.6139;
    const centerLng = 77.2090;
    // ~111,195 m per degree latitude -> 0.002698 deg ≈ 300 m, 0.00315 deg ≈ 350 m, 0.004 deg ≈ 445 m.
    const insideLat = 28.6145; // ~67 m
    const edgeLat = 28.616598; // ~300 m
    const justOutsideBandLat = 28.61665; // ~306 m (inside hysteresis buffer)
    const outsideLat = 28.6179; // ~445 m (well past 300 + 25 = 325 m)

    test('GEO-01: exact edge and hysteresis band do not trigger EXIT', () {
      final now = DateTime(2026, 12, 21, 12, 0);
      final atEdge = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_1',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 300,
        fixLat: edgeLat,
        fixLng: centerLng,
        accuracyMeters: 15,
        currentState: const SafeZoneEvalState(geofenceId: 'gf_1'),
        now: now,
      );
      expect(atEdge.transition, SafeZoneTransition.none);
      expect(atEdge.shouldNotify, false);

      final inBand = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_1',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 300,
        fixLat: justOutsideBandLat,
        fixLng: centerLng,
        accuracyMeters: 15,
        currentState: atEdge.nextState,
        now: now.add(const Duration(seconds: 30)),
      );
      expect(inBand.transition, SafeZoneTransition.none);
      expect(inBand.shouldNotify, false);
    });

    test('GEO-02: staying outside for 30 minutes produces exactly ONE EXIT push', () {
      final start = DateTime(2026, 12, 21, 12, 0);
      var state = const SafeZoneEvalState(geofenceId: 'gf_1');
      var exitPushes = 0;

      for (var i = 0; i < 15; i++) {
        final res = SafeZoneEvaluator.evaluate(
          geofenceId: 'gf_1',
          centerLat: centerLat,
          centerLng: centerLng,
          rawRadiusMeters: 300,
          fixLat: outsideLat,
          fixLng: centerLng,
          accuracyMeters: 15,
          currentState: state,
          now: start.add(Duration(minutes: i * 2)),
        );
        state = res.nextState;
        if (res.shouldNotify && res.transition == SafeZoneTransition.exit) {
          exitPushes++;
        }
      }

      expect(exitPushes, 1);
      expect(state.isOutside, true);
    });

    test('GEO-03: GPS jitter alternating across edge produces NO alert storm', () {
      final start = DateTime(2026, 12, 21, 12, 0);
      var state = const SafeZoneEvalState(geofenceId: 'gf_1');
      var pushes = 0;

      for (var i = 0; i < 40; i++) {
        final lat = i.isEven ? outsideLat : insideLat;
        final res = SafeZoneEvaluator.evaluate(
          geofenceId: 'gf_1',
          centerLat: centerLat,
          centerLng: centerLng,
          rawRadiusMeters: 300,
          fixLat: lat,
          fixLng: centerLng,
          accuracyMeters: 15,
          currentState: state,
          now: start.add(Duration(seconds: i * 25)),
        );
        state = res.nextState;
        if (res.shouldNotify) pushes++;
      }

      // Single-fix alternating jitter never reaches 2 consecutive dwell fixes.
      expect(pushes, 0);
    });

    test('GEO-04: poor accuracy (500 m) is rejected and does NOT trigger EXIT', () {
      final now = DateTime(2026, 12, 21, 12, 0);
      final res = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_1',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 300,
        fixLat: outsideLat,
        fixLng: centerLng,
        accuracyMeters: 500,
        currentState: const SafeZoneEvalState(geofenceId: 'gf_1'),
        now: now,
      );
      expect(res.ignoredForLowAccuracy, true);
      expect(res.transition, SafeZoneTransition.none);
      expect(res.shouldNotify, false);
    });

    test('GEO-05: real exit then real return sends 1 EXIT and 1 ENTER push', () {
      final t0 = DateTime(2026, 12, 21, 12, 0);
      var state = const SafeZoneEvalState(geofenceId: 'gf_1');

      // 2 consecutive outside fixes -> EXIT push
      final e1 = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_1',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 300,
        fixLat: outsideLat,
        fixLng: centerLng,
        accuracyMeters: 15,
        currentState: state,
        now: t0,
      );
      expect(e1.shouldNotify, false);
      state = e1.nextState;

      final e2 = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_1',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 300,
        fixLat: outsideLat,
        fixLng: centerLng,
        accuracyMeters: 15,
        currentState: state,
        now: t0.add(const Duration(seconds: 30)),
      );
      expect(e2.transition, SafeZoneTransition.exit);
      expect(e2.shouldNotify, true);
      state = e2.nextState;

      // 2 consecutive inside fixes -> ENTER (return home) push
      final r1 = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_1',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 300,
        fixLat: insideLat,
        fixLng: centerLng,
        accuracyMeters: 15,
        currentState: state,
        now: t0.add(const Duration(minutes: 5)),
      );
      expect(r1.shouldNotify, false);
      state = r1.nextState;

      final r2 = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_1',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 300,
        fixLat: insideLat,
        fixLng: centerLng,
        accuracyMeters: 15,
        currentState: state,
        now: t0.add(const Duration(minutes: 6)),
      );
      expect(r2.transition, SafeZoneTransition.enter);
      expect(r2.shouldNotify, true);
      state = r2.nextState;

      // State round-trips through JSON cleanly for persistence across restarts.
      final restored = SafeZoneEvalState.fromJson(state.toJson());
      expect(restored.geofenceId, 'gf_1');
      expect(restored.isOutside, false);
      expect(restored.lastExitAlertAt, isNotNull);
      expect(restored.lastEnterAlertAt, isNotNull);
    });

    test('GEO-06: invalid radii (0, negative, NaN) rejected; huge radius clamped', () {
      expect(SafeZoneEvaluator.validateRadius(0), isNull);
      expect(SafeZoneEvaluator.validateRadius(-100), isNull);
      expect(SafeZoneEvaluator.validateRadius(double.nan), isNull);
      expect(SafeZoneEvaluator.validateRadius(10), 50);
      expect(SafeZoneEvaluator.validateRadius(999999), 10000);

      final invalidRes = SafeZoneEvaluator.evaluate(
        geofenceId: 'gf_bad',
        centerLat: centerLat,
        centerLng: centerLng,
        rawRadiusMeters: 0,
        fixLat: outsideLat,
        fixLng: centerLng,
        accuracyMeters: 10,
        currentState: const SafeZoneEvalState(geofenceId: 'gf_bad'),
        now: DateTime.now(),
      );
      expect(invalidRes.invalidZone, true);
      expect(invalidRes.shouldNotify, false);
    });
  });
}
