import 'package:elder_care/core/services/adaptive_location_policy.dart';
import 'package:elder_care/core/services/location_realtime_manager.dart';
import 'package:elder_care/modules/dashboard/controllers/nav_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

void main() {
  group('AdaptiveLocationPolicy tracking mode tests', () {
    const baseLat = 28.6139;
    const baseLng = 77.2090;
    const tinyMoveLat = 28.6140; // ~11 m
    const bigMoveLat = 28.6145; // ~67 m

    test('starts in moving mode, transitions to stationary after low displacement streak', () {
      final first = AdaptiveLocationPolicy.evaluateTrackingMode(
        isOutsideSafeZone: false,
        previousLat: null,
        previousLng: null,
        currentLat: baseLat,
        currentLng: baseLng,
        currentStationaryStreak: 0,
      );
      expect(first.mode, TrackingMode.moving);
      expect(first.stationaryStreak, 0);

      final second = AdaptiveLocationPolicy.evaluateTrackingMode(
        isOutsideSafeZone: false,
        previousLat: baseLat,
        previousLng: baseLng,
        currentLat: tinyMoveLat,
        currentLng: baseLng,
        currentStationaryStreak: first.stationaryStreak,
      );
      expect(second.mode, TrackingMode.moving);
      expect(second.stationaryStreak, 1);

      final third = AdaptiveLocationPolicy.evaluateTrackingMode(
        isOutsideSafeZone: false,
        previousLat: tinyMoveLat,
        previousLng: baseLng,
        currentLat: baseLat,
        currentLng: baseLng,
        currentStationaryStreak: second.stationaryStreak,
      );
      expect(third.mode, TrackingMode.stationary);
      expect(third.stationaryStreak, 2);
      expect(
        AdaptiveLocationPolicy.intervalForMode(third.mode),
        const Duration(minutes: 12),
      );
      expect(
        AdaptiveLocationPolicy.accuracyForMode(third.mode),
        LocationAccuracy.medium,
      );
    });

    test('switches back to moving on significant displacement and escalates on breach', () {
      final moving = AdaptiveLocationPolicy.evaluateTrackingMode(
        isOutsideSafeZone: false,
        previousLat: baseLat,
        previousLng: baseLng,
        currentLat: bigMoveLat,
        currentLng: baseLng,
        currentStationaryStreak: 5,
      );
      expect(moving.mode, TrackingMode.moving);
      expect(moving.stationaryStreak, 0);
      expect(moving.displacementMeters!, greaterThan(30));

      final breach = AdaptiveLocationPolicy.evaluateTrackingMode(
        isOutsideSafeZone: true,
        previousLat: baseLat,
        previousLng: baseLng,
        currentLat: baseLat,
        currentLng: baseLng,
        currentStationaryStreak: 10,
      );
      expect(breach.mode, TrackingMode.breach);
      expect(breach.stationaryStreak, 0);
      expect(
        AdaptiveLocationPolicy.intervalForMode(breach.mode),
        const Duration(seconds: 25),
      );
      expect(
        AdaptiveLocationPolicy.accuracyForMode(breach.mode),
        LocationAccuracy.high,
      );
    });
  });

  group('AdaptiveLocationPolicy DB write throttling tests', () {
    final now = DateTime(2026, 12, 20, 12, 0);
    const lat1 = 28.6139;
    const lng1 = 77.2090;
    const latMoved35m = 28.61422; // ~36 m
    const latMoved70m = 28.61453; // ~70 m

    test('writes initial location and rejects invalid coordinates', () {
      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: 0,
          lng: 0,
          lastDbLat: null,
          lastDbLng: null,
          lastDbSyncAt: null,
          nextRetryAllowedAt: null,
          now: now,
          isDirty: true,
          isLifecycleFlush: false,
        ),
        false,
      );

      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: lat1,
          lng: lng1,
          lastDbLat: null,
          lastDbLng: null,
          lastDbSyncAt: null,
          nextRetryAllowedAt: null,
          now: now,
          isDirty: true,
          isLifecycleFlush: false,
        ),
        true,
      );
    });

    test('blocks redundant flushes and respects cooldown, distance, backup, and backoff', () {
      // Not dirty lifecycle flush -> skip
      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: latMoved70m,
          lng: lng1,
          lastDbLat: lat1,
          lastDbLng: lng1,
          lastDbSyncAt: now.subtract(const Duration(minutes: 5)),
          nextRetryAllowedAt: null,
          now: now,
          isDirty: false,
          isLifecycleFlush: true,
        ),
        false,
      );

      // Dirty flush inside 60s cooldown -> skip
      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: latMoved70m,
          lng: lng1,
          lastDbLat: lat1,
          lastDbLng: lng1,
          lastDbSyncAt: now.subtract(const Duration(seconds: 30)),
          nextRetryAllowedAt: null,
          now: now,
          isDirty: true,
          isLifecycleFlush: true,
        ),
        false,
      );

      // Dirty flush after 90s with >=25m movement -> write
      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: latMoved35m,
          lng: lng1,
          lastDbLat: lat1,
          lastDbLng: lng1,
          lastDbSyncAt: now.subtract(const Duration(seconds: 90)),
          nextRetryAllowedAt: null,
          now: now,
          isDirty: true,
          isLifecycleFlush: true,
        ),
        true,
      );

      // Periodic 15-min backup while stationary -> write
      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: lat1,
          lng: lng1,
          lastDbLat: lat1,
          lastDbLng: lng1,
          lastDbSyncAt: now.subtract(const Duration(minutes: 15)),
          nextRetryAllowedAt: null,
          now: now,
          isDirty: true,
          isLifecycleFlush: false,
        ),
        true,
      );

      // Periodic write after 3 min with >=50m displacement -> write
      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: latMoved70m,
          lng: lng1,
          lastDbLat: lat1,
          lastDbLng: lng1,
          lastDbSyncAt: now.subtract(const Duration(minutes: 3)),
          nextRetryAllowedAt: null,
          now: now,
          isDirty: true,
          isLifecycleFlush: false,
        ),
        true,
      );

      // During retry backoff -> skip even if stale
      expect(
        AdaptiveLocationPolicy.shouldWriteLocationToDb(
          lat: latMoved70m,
          lng: lng1,
          lastDbLat: lat1,
          lastDbLng: lng1,
          lastDbSyncAt: now.subtract(const Duration(minutes: 30)),
          nextRetryAllowedAt: now.add(const Duration(seconds: 40)),
          now: now,
          isDirty: true,
          isLifecycleFlush: false,
        ),
        false,
      );
    });
  });

  group('LocationRealtimeManager consolidation tests', () {
    tearDown(() {
      LocationRealtimeManager.instance.clearAll();
    });

    test('consolidates multiple listeners on one topic and dispatches valid updates', () {
      final manager = LocationRealtimeManager.instance;
      final receivedA = <ReceiverLocationUpdate>[];
      final receivedB = <ReceiverLocationUpdate>[];

      final unsubA = manager.subscribe(
        'rx_1',
        receivedA.add,
        connectRealtime: false,
      );
      final unsubB = manager.subscribe(
        'rx_1',
        receivedB.add,
        connectRealtime: false,
      );

      expect(manager.activeTopicCount, 1);
      expect(manager.listenerCountFor('rx_1'), 2);

      // Invalid payload ignored
      manager.dispatchForTest('rx_1', {'latitude': 0, 'longitude': 0});
      expect(receivedA, isEmpty);
      expect(receivedB, isEmpty);

      // Valid payload delivered to both listeners
      manager.dispatchForTest('rx_1', {
        'latitude': 28.6139,
        'longitude': 77.2090,
        'updated_at': '2026-12-20T12:00:00.000Z',
      });
      expect(receivedA.length, 1);
      expect(receivedB.length, 1);
      expect(receivedA.first.latitude, 28.6139);

      // Unsubscribing one keeps topic active for the other
      unsubA();
      expect(manager.activeTopicCount, 1);
      expect(manager.listenerCountFor('rx_1'), 1);

      // Unsubscribing last listener closes topic
      unsubB();
      expect(manager.activeTopicCount, 0);
      expect(manager.listenerCountFor('rx_1'), 0);
    });

    test('clearAll removes all listeners and topics cleanly', () {
      final manager = LocationRealtimeManager.instance;
      manager.subscribe('rx_a', (_) {}, connectRealtime: false);
      manager.subscribe('rx_b', (_) {}, connectRealtime: false);
      expect(manager.activeTopicCount, 2);

      manager.clearAll();
      expect(manager.activeTopicCount, 0);
    });
  });

  group('NavController single active map surface tracking', () {
    test('retains last map tab on Chat/Profile and swaps between Home and Location', () {
      final nav = NavController();
      nav.onInit();
      expect(nav.activeMapTab.value, 0);

      nav.changeTab(1); // Chat
      expect(nav.activeMapTab.value, 0);

      nav.changeTab(2); // Location
      expect(nav.activeMapTab.value, 2);

      nav.changeTab(3); // Profile
      expect(nav.activeMapTab.value, 2);

      nav.changeTab(0); // Home
      expect(nav.activeMapTab.value, 0);

      nav.reset();
      expect(nav.selectedIndex.value, 0);
      expect(nav.activeMapTab.value, 0);
      nav.onClose();
    });
  });
}
