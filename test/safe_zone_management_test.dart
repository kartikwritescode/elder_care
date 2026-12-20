import 'package:elder_care/modules/caregiver/controllers/location_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

void main() {
  group('Coordinate validation', () {
    test('rejects null, zero, non-finite, and out-of-bounds coordinates', () {
      expect(LocationController.isValidCoordinate(null), false);
      expect(LocationController.isValidCoordinate(const LatLng(0, 0)), false);
      expect(
        LocationController.isValidCoordinate(const LatLng(double.nan, 77.0)),
        false,
      );
      expect(
        LocationController.isValidCoordinate(const LatLng(28.0, double.infinity)),
        false,
      );
      // Note: LatLng clamps latitude to [-90, 90] and wraps longitude in Google Maps.
      expect(
        LocationController.isValidCoordinate(const LatLng(28.6139, 77.2090)),
        true,
      );
      expect(
        LocationController.isValidCoordinate(const LatLng(-33.8688, 151.2093)),
        true,
      );
    });
  });

  group('Google Maps directions URL builder', () {
    test('builds exact required directions URI structure', () {
      final uri = LocationController.buildDirectionsUri(
        const LatLng(28.6139, 77.2090),
      );
      expect(
        uri.toString(),
        'https://www.google.com/maps/dir/?api=1&destination=28.613900,77.209000&travelmode=driving',
      );
      expect(uri.scheme, 'https');
      expect(uri.host, 'www.google.com');
      expect(uri.queryParameters['api'], '1');
      expect(uri.queryParameters['destination'], '28.613900,77.209000');
      expect(uri.queryParameters['travelmode'], 'driving');
    });
  });

  group('Formatting helpers', () {
    test('formats coordinates and distances clearly', () {
      expect(
        LocationController.formatCoordinates(const LatLng(28.6139, 77.2090)),
        '28.6139° N, 77.2090° E',
      );
      expect(
        LocationController.formatCoordinates(const LatLng(-33.8688, -151.2093)),
        '33.8688° S, 151.2093° W',
      );
      expect(LocationController.formatDistance(245.4), '245 m');
      expect(LocationController.formatDistance(1540), '1.5 km');
      expect(LocationController.formatDistance(12400), '12 km');
    });
  });

  group('Safe Zone state transitions', () {
    const center = LatLng(28.6139, 77.2090);
    const nearbyInside = LatLng(28.6145, 77.2095); // ~83 m away
    const farOutside = LatLng(28.6239, 77.2090); // ~1.1 km away

    test('returns none when geofence is inactive or center is null', () {
      final inactive = LocationController.evaluateGeofenceState(
        isActive: false,
        center: center,
        radiusMeters: 300,
        receiver: nearbyInside,
        previouslyOutside: true,
        currentStatus: SafeZoneStatus.outside,
      );
      expect(inactive.status, SafeZoneStatus.none);
      expect(inactive.triggered, false);
      expect(inactive.wasOutside, false);
      expect(inactive.distanceMeters, isNull);

      final missingCenter = LocationController.evaluateGeofenceState(
        isActive: true,
        center: null,
        radiusMeters: 300,
        receiver: nearbyInside,
        previouslyOutside: false,
        currentStatus: SafeZoneStatus.inside,
      );
      expect(missingCenter.status, SafeZoneStatus.none);
    });

    test('returns inside -> outside -> returned on real movement', () {
      final inside = LocationController.evaluateGeofenceState(
        isActive: true,
        center: center,
        radiusMeters: 300,
        receiver: nearbyInside,
        previouslyOutside: false,
        currentStatus: SafeZoneStatus.inside,
      );
      expect(inside.status, SafeZoneStatus.inside);
      expect(inside.triggered, false);
      expect(inside.wasOutside, false);
      expect(inside.distanceMeters, isNotNull);
      expect(inside.distanceMeters!, lessThan(300));

      final exited = LocationController.evaluateGeofenceState(
        isActive: true,
        center: center,
        radiusMeters: 300,
        receiver: farOutside,
        previouslyOutside: inside.wasOutside,
        currentStatus: inside.status,
      );
      expect(exited.status, SafeZoneStatus.outside);
      expect(exited.triggered, true);
      expect(exited.wasOutside, true);
      expect(exited.distanceMeters!, greaterThan(300));

      final reEntered = LocationController.evaluateGeofenceState(
        isActive: true,
        center: center,
        radiusMeters: 300,
        receiver: nearbyInside,
        previouslyOutside: exited.wasOutside,
        currentStatus: exited.status,
      );
      expect(reEntered.status, SafeZoneStatus.returned);
      expect(reEntered.triggered, false);
      expect(reEntered.wasOutside, false);
      expect(reEntered.distanceMeters!, lessThan(300));

      final staysReturned = LocationController.evaluateGeofenceState(
        isActive: true,
        center: center,
        radiusMeters: 300,
        receiver: nearbyInside,
        previouslyOutside: reEntered.wasOutside,
        currentStatus: reEntered.status,
      );
      expect(staysReturned.status, SafeZoneStatus.returned);
      expect(staysReturned.triggered, false);
    });

    test('handles missing or invalid receiver location without triggering alert', () {
      final result = LocationController.evaluateGeofenceState(
        isActive: true,
        center: center,
        radiusMeters: 300,
        receiver: null,
        previouslyOutside: false,
        currentStatus: SafeZoneStatus.inside,
      );
      expect(result.status, SafeZoneStatus.inside);
      expect(result.triggered, false);
      expect(result.distanceMeters, isNull);
    });
  });
}
