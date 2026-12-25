import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/emergency_alert_service.dart';
import 'package:elder_care/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/views/caregiver_dashboard.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Recorded HTTP request made by Supabase / FcmService during a test.
class RecordedRequest {
  final String method;
  final Uri uri;
  final Map<String, String> headers;
  final String body;

  RecordedRequest({
    required this.method,
    required this.uri,
    required this.headers,
    required this.body,
  });

  dynamic get jsonBody {
    if (body.isEmpty) return null;
    try {
      return jsonDecode(body);
    } catch (_) {
      return body;
    }
  }
}

/// Mutable fake HTTP client injected into Supabase.initialize so the real,
/// unmodified ReceiverDashboardController.sendSOS() and
/// FcmService.sendNotification() execute against controlled REST + Edge Function
/// responses.
class FakeSupabaseHttpClient extends http.BaseClient {
  final List<RecordedRequest> requests = [];

  List<Map<String, dynamic>> careLinks = [];
  int sosInsertStatus = 201;
  String sosInsertedId = 'sos-alert-001';
  String? sosInsertErrorBody;
  Object? sosInsertException;
  Duration sosInsertDelay = Duration.zero;
  List<Map<String, dynamic>> unhandledSosRows = [];
  bool simulateEmptySosPatch = false;

  int sendFcmStatus = 200;
  String sendFcmBody = '{"success":true}';
  String? Function(dynamic jsonBody)? sendFcmBodyBuilder;
  Object? sendFcmException;
  Duration sendFcmDelay = Duration.zero;
  bool simulateNotNullLatLng = false;

  void reset() {
    requests.clear();
    careLinks = [];
    sosInsertStatus = 201;
    sosInsertedId = 'sos-alert-001';
    sosInsertErrorBody = null;
    sosInsertException = null;
    sosInsertDelay = Duration.zero;
    unhandledSosRows = [];
    simulateEmptySosPatch = false;
    simulateNotNullLatLng = false;
    sendFcmStatus = 200;
    sendFcmBody = '{"success":true}';
    sendFcmBodyBuilder = null;
    sendFcmException = null;
    sendFcmDelay = Duration.zero;
  }

  List<RecordedRequest> get sosInserts => requests
      .where((r) => r.method.toUpperCase() == 'POST' && r.uri.path.endsWith('/rest/v1/sos_alerts'))
      .toList();

  List<RecordedRequest> get sosPatches => requests
      .where((r) => r.method.toUpperCase() == 'PATCH' && r.uri.path.endsWith('/rest/v1/sos_alerts'))
      .toList();

  List<RecordedRequest> get careLinkQueries => requests
      .where((r) => r.method.toUpperCase() == 'GET' && r.uri.path.endsWith('/rest/v1/care_links'))
      .toList();

  bool _isFcmUri(Uri uri) => uri.path.endsWith('/send-fcm');

  List<RecordedRequest> get fcmCalls => requests
      .where((r) => r.method.toUpperCase() == 'POST' && _isFcmUri(r.uri))
      .toList();

  http.StreamedResponse _json(int status, String body, {http.BaseRequest? request}) {
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      request: request,
      headers: const {'content-type': 'application/json; charset=utf-8'},
    );
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bodyBytes = await request.finalize().toBytes();
    final bodyStr = utf8.decode(bodyBytes);
    requests.add(
      RecordedRequest(
        method: request.method,
        uri: request.url,
        headers: Map<String, String>.from(request.headers),
        body: bodyStr,
      ),
    );

    final path = request.url.path;
    final method = request.method.toUpperCase();

    if (path.endsWith('/auth/v1/token')) {
      return _json(200, _fakeSessionResponseJson(), request: request);
    }
    if (path.endsWith('/auth/v1/user')) {
      return _json(200, jsonEncode(_fakeUserJson()), request: request);
    }
    if (path.endsWith('/auth/v1/logout')) {
      return _json(204, '', request: request);
    }

    if (path.endsWith('/rest/v1/sos_alerts') && request.method == 'POST') {
      if (sosInsertDelay > Duration.zero) {
        await Future.delayed(sosInsertDelay);
      }
      if (sosInsertException != null) {
        throw sosInsertException!;
      }
      if (sosInsertStatus >= 400) {
        return _json(
          sosInsertStatus,
          sosInsertErrorBody ??
              jsonEncode({
                'code': 'PGRST000',
                'message': 'Simulated insert failure',
                'details': null,
                'hint': null,
              }),
          request: request,
        );
      }
      if (simulateNotNullLatLng && bodyStr.isNotEmpty) {
        try {
          final parsed = jsonDecode(bodyStr) as Map<String, dynamic>;
          if (parsed['lat'] == null || parsed['lng'] == null) {
            return _json(
              400,
              jsonEncode({
                'code': '23502',
                'message': 'null value in column "lat" violates not-null constraint',
              }),
              request: request,
            );
          }
        } catch (_) {}
      }
      final accept = request.headers['accept'] ?? '';
      if (accept.contains('application/vnd.pgrst.object+json')) {
        return _json(201, jsonEncode({'id': sosInsertedId}), request: request);
      }
      return _json(201, jsonEncode([{'id': sosInsertedId}]), request: request);
    }

    if (path.endsWith('/rest/v1/sos_alerts') && method == 'PATCH') {
      if (request.url.queryParameters.containsKey('select')) {
        if (simulateEmptySosPatch) {
          return _json(200, jsonEncode([]), request: request);
        }
        final idQuery = request.url.queryParameters['id'] ?? '';
        if (idQuery.startsWith('in.(') && idQuery.endsWith(')')) {
          final rawIds = idQuery
              .substring(4, idQuery.length - 1)
              .split(',')
              .map((id) => id.replaceAll('"', '').trim())
              .where((id) => id.isNotEmpty);
          return _json(
            200,
            jsonEncode(rawIds.map((id) => {'id': id}).toList()),
            request: request,
          );
        }
        final singleId = idQuery.startsWith('eq.') ? idQuery.substring(3) : 'sos-alert-001';
        return _json(200, jsonEncode([{'id': singleId}]), request: request);
      }
      return _json(204, '', request: request);
    }

    if (path.endsWith('/rest/v1/sos_alerts') && method == 'GET') {
      if (simulateNotNullLatLng && bodyStr.isNotEmpty) {
        try {
          final parsed = jsonDecode(bodyStr) as Map<String, dynamic>;
          if (parsed['lat'] == null || parsed['lng'] == null) {
            return _json(
              400,
              jsonEncode({
                'code': '23502',
                'message': 'null value in column "lat" violates not-null constraint',
              }),
              request: request,
            );
          }
        } catch (_) {}
      }
      final accept = request.headers['accept'] ?? '';
      if (accept.contains('application/vnd.pgrst.object+json')) {
        if (unhandledSosRows.isEmpty) {
          return _json(200, 'null', request: request);
        }
        return _json(200, jsonEncode(unhandledSosRows.first), request: request);
      }
      return _json(200, jsonEncode(unhandledSosRows), request: request);
    }

    if (path.endsWith('/rest/v1/care_links') && request.method == 'GET') {
      if (simulateNotNullLatLng && bodyStr.isNotEmpty) {
        try {
          final parsed = jsonDecode(bodyStr) as Map<String, dynamic>;
          if (parsed['lat'] == null || parsed['lng'] == null) {
            return _json(
              400,
              jsonEncode({
                'code': '23502',
                'message': 'null value in column "lat" violates not-null constraint',
              }),
              request: request,
            );
          }
        } catch (_) {}
      }
      final accept = request.headers['accept'] ?? '';
      final expectsObject = accept.contains('application/vnd.pgrst.object+json');
      if (expectsObject) {
        if (careLinks.length != 1) {
          return _json(
            406,
            jsonEncode({
              'code': 'PGRST116',
              'details': 'The result contains ${careLinks.length} rows',
              'hint': null,
              'message': 'JSON object requested, multiple (or no) rows returned',
            }),
            request: request,
          );
        }
        return _json(200, jsonEncode(careLinks.first), request: request);
      }
      return _json(200, jsonEncode(careLinks), request: request);
    }

    if (_isFcmUri(request.url) && method == 'POST') {
      if (sendFcmDelay > Duration.zero) {
        await Future.delayed(sendFcmDelay);
      }
      if (sendFcmException != null) {
        throw sendFcmException!;
      }
      if (sendFcmBodyBuilder != null && bodyStr.isNotEmpty) {
        try {
          final built = sendFcmBodyBuilder!(jsonDecode(bodyStr));
          if (built != null) {
            return _json(sendFcmStatus, built, request: request);
          }
        } catch (_) {}
      }
      if (sendFcmStatus >= 200 && sendFcmStatus < 300 && bodyStr.isNotEmpty) {
        try {
          final parsed = jsonDecode(bodyStr);
          if (parsed is Map && parsed['receiverIds'] is List) {
            final ids = (parsed['receiverIds'] as List).map((e) => e.toString()).toList();
            return _json(
              sendFcmStatus,
              jsonEncode({
                'success': true,
                'sentCount': ids.length,
                'failedCount': 0,
                'skippedNoTokenCount': 0,
                'results': ids.map((id) => {'receiverId': id, 'ok': true}).toList(),
              }),
              request: request,
            );
          }
        } catch (_) {}
      }
      return _json(sendFcmStatus, sendFcmBody, request: request);
    }

    return _json(200, '[]', request: request);
  }
}

class FakeGeolocatorPlatform extends GeolocatorPlatform
    with MockPlatformInterfaceMixin {
  Position? currentPosition;
  Object? currentPositionError;
  Duration currentPositionDelay = Duration.zero;
  Position? lastKnownPosition;
  Object? lastKnownPositionError;
  bool locationServiceEnabled = true;
  LocationPermission permission = LocationPermission.whileInUse;

  int getCurrentPositionCalls = 0;
  int getLastKnownPositionCalls = 0;
  LocationAccuracy? lastRequestedAccuracy;
  Duration? lastRequestedTimeLimit;

  void reset() {
    currentPosition = null;
    currentPositionError = null;
    currentPositionDelay = Duration.zero;
    lastKnownPosition = null;
    lastKnownPositionError = null;
    locationServiceEnabled = true;
    permission = LocationPermission.whileInUse;
    getCurrentPositionCalls = 0;
    getLastKnownPositionCalls = 0;
    lastRequestedAccuracy = null;
    lastRequestedTimeLimit = null;
  }

  @override
  Future<bool> isLocationServiceEnabled() async => locationServiceEnabled;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async => permission;

  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) async {
    getCurrentPositionCalls++;
    lastRequestedAccuracy = locationSettings?.accuracy;
    lastRequestedTimeLimit = locationSettings?.timeLimit;
    if (currentPositionDelay > Duration.zero) {
      await Future.delayed(currentPositionDelay);
    }
    if (currentPositionError != null) {
      throw currentPositionError!;
    }
    if (currentPosition == null) {
      throw TimeoutException('Simulated GPS timeout');
    }
    return currentPosition!;
  }

  @override
  Future<Position?> getLastKnownPosition({bool forceLocationManager = false}) async {
    getLastKnownPositionCalls++;
    if (lastKnownPositionError != null) {
      throw lastKnownPositionError!;
    }
    return lastKnownPosition;
  }
}

String _makeJwt({required String sub, int? expSeconds}) {
  String b64u(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return '${b64u({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${b64u({'sub': sub, 'role': 'authenticated', 'exp': expSeconds ?? (nowSec + 3600)})}.'
      'fakesig';
}

const _receiverId = '11111111-1111-4111-8111-111111111111';
const _caregiver1 = '22222222-2222-4222-8222-222222222222';
const _caregiver2 = '33333333-3333-4333-8333-333333333333';
const _caregiver3 = '44444444-4444-4444-8444-444444444444';

Map<String, dynamic> _fakeUserJson() => {
      'id': _receiverId,
      'aud': 'authenticated',
      'role': 'authenticated',
      'email': 'elder@test.local',
      'app_metadata': {'provider': 'email', 'providers': ['email']},
      'user_metadata': {},
      'created_at': '2026-01-01T00:00:00.000Z',
    };

String _fakeSessionResponseJson() {
  final expiresAt = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 3600;
  return jsonEncode({
    'access_token': _makeJwt(sub: _receiverId, expSeconds: expiresAt),
    'token_type': 'bearer',
    'expires_in': 3600,
    'expires_at': expiresAt,
    'refresh_token': 'fake-refresh-token',
    'user': _fakeUserJson(),
  });
}

Position _makePosition({
  required double lat,
  required double lng,
  required DateTime timestamp,
  double accuracy = 10.0,
}) {
  return Position(
    latitude: lat,
    longitude: lng,
    timestamp: timestamp,
    accuracy: accuracy,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: 0,
    headingAccuracy: 0,
    speed: 0,
    speedAccuracy: 0,
  );
}

Future<void> _signInReceiver() async {
  await Supabase.instance.client.auth.signInWithPassword(
    email: 'elder@test.local',
    password: 'fake-password',
  );
}

/// Runs `ctrl.sendSOS()` in an isolated error zone so `Get.snackbar`'s
/// unawaited `GetQueue.add` error in headless VM tests does not abort
/// assertions of the real SOS network/state behavior.
Future<void> _invokeSendSOS(ReceiverDashboardController ctrl) async {
  final done = Completer<void>();
  runZonedGuarded(
    () async {
      try {
        await ctrl.sendSOS();
      } finally {
        if (!done.isCompleted) done.complete();
      }
    },
    (err, st) {
      // Headless VM has no GetMaterialApp overlay; ignore Get.snackbar null-context Error.
      if (!done.isCompleted) done.complete();
    },
  );
  await done.future;
  await Future<void>.delayed(Duration.zero);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fakeHttp = FakeSupabaseHttpClient();
  final fakeGeo = FakeGeolocatorPlatform();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
    GeolocatorPlatform.instance = fakeGeo;
    await Supabase.initialize(
      url: 'https://fake-sos-audit.supabase.co',
      anonKey: 'fake-anon-key',
      httpClient: fakeHttp,
      debug: false,
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
      ),
    );
  });

  setUp(() async {
    Get.testMode = true;
    fakeHttp.reset();
    fakeGeo.reset();
    await CacheService.instance.remove(
      CacheService.userKey(_receiverId, 'pending_sos_queue'),
    );
    await _signInReceiver();
  });

  tearDown(() {
    Get.reset();
  });

  group('SOS automated audit (current code on disk)', () {
    test('SOS-01: zero linked caregivers -> 1 DB insert, 0 pushes, code still enters "SOS Sent" snackbar path', () async {
      fakeHttp.careLinks = [];
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.careLinkQueries.length, 1);
      expect(fakeHttp.fcmCalls.length, 0);
      expect(ctrl.isSendingSOS.value, false);
    });

    test('SOS-02: one linked caregiver -> saved once and pushed once (includes notification block)', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      final inserted = fakeHttp.sosInserts.single.jsonBody as Map<String, dynamic>;
      expect(inserted['user_id'], _receiverId);
      expect(inserted['lat'], 12.9716);
      expect(inserted['lng'], 77.5946);
      expect(inserted['handled'], false);
      expect(inserted['message'], 'Emergency SOS triggered');

      expect(fakeHttp.fcmCalls.length, 1);
      final fcmBody = fakeHttp.fcmCalls.single.jsonBody as Map<String, dynamic>;
      expect(fcmBody['receiverId'], _caregiver1);
      expect(fcmBody['data']['type'], 'sos');
      expect(fcmBody['notification'], isNotNull);
      expect(fcmBody['data']['sos_alert_id'], 'sos-alert-001');
      expect(fcmBody['data'].containsKey('lat'), false);
      expect(ctrl.isSendingSOS.value, false);
    });

    test('SOS-03: three linked caregivers -> 1 batched push targeting all 3 caregivers', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
        {'caregiver_id': _caregiver2},
        {'caregiver_id': _caregiver3},
      ];
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.careLinkQueries.length, 1);
      expect(
        fakeHttp.careLinkQueries.single.headers['accept'] ?? '',
        isNot(contains('application/vnd.pgrst.object+json')),
      );
      expect(fakeHttp.fcmCalls.length, 1);
      final targets = ((fakeHttp.fcmCalls.single.jsonBody as Map<String, dynamic>)['receiverIds'] as List)
          .map((e) => e.toString())
          .toSet();
      expect(targets, {_caregiver1, _caregiver2, _caregiver3});
      expect(ctrl.isSendingSOS.value, false);
    });

    test('SOS-04: insert fails (HTTP 500) -> 0 pushes, queued offline, resets isSendingSOS', () async {
      fakeHttp.sosInsertStatus = 500;
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.fcmCalls.length, 0);
      expect(ctrl.isSendingSOS.value, false);
      final queued = CacheService.instance.get<List<dynamic>>(
        CacheService.userKey(_receiverId, 'pending_sos_queue'),
        fromJson: (raw) => raw is List ? raw : const [],
      );
      expect(queued?.data.length, 1);
    });

    test('SOS-05: insert succeeds, send-fcm returns HTTP 500 -> retried once, truthful failure path', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeHttp.sendFcmStatus = 500;
      fakeHttp.sendFcmBody = '{"error":"Failed to dispatch notification"}';
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.fcmCalls.length, 2); // initial + 1 transient 5xx retry
      expect(ctrl.isSendingSOS.value, false);
    });

    test('SOS-05b: insert succeeds, send-fcm returns HTTP 404 (no device token) -> result bool ignored', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeHttp.sendFcmStatus = 404;
      fakeHttp.sendFcmBody = '{"error":"Recipient has no registered device token"}';
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.fcmCalls.length, 1);
      expect(ctrl.isSendingSOS.value, false);
    });

    test('SOS-06: GPS times out with no last position -> sends null lat/lng (and falls back to 0.0 on 23502)', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeGeo.currentPositionError = TimeoutException('GPS timeout after 10s');
      fakeGeo.lastKnownPosition = null;

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeGeo.getCurrentPositionCalls, 1);
      expect(fakeGeo.lastRequestedAccuracy, LocationAccuracy.high);
      expect(fakeGeo.lastRequestedTimeLimit, const Duration(seconds: 10));
      expect(fakeGeo.getLastKnownPositionCalls, 1);
      expect(fakeHttp.sosInserts.length, 1);
      final inserted = fakeHttp.sosInserts.single.jsonBody as Map<String, dynamic>;
      expect(inserted['lat'], isNull);
      expect(inserted['lng'], isNull);
      expect(inserted['message'], 'Emergency SOS triggered (Location unavailable)');
      expect(fakeHttp.fcmCalls.length, 1);
      final fcmBody = fakeHttp.fcmCalls.single.jsonBody as Map<String, dynamic>;
      expect(fcmBody['data']['body'], contains('location unavailable'));

      // Verify automatic 23502 fallback for NOT NULL schemas
      fakeHttp.requests.clear();
      fakeHttp.simulateNotNullLatLng = true;
      await _invokeSendSOS(ctrl);
      expect(fakeHttp.sosInserts.length, 2);
      final retryBody = fakeHttp.sosInserts.last.jsonBody as Map<String, dynamic>;
      expect(retryBody['lat'], 0.0);
      expect(retryBody['lng'], 0.0);
    });

    test('SOS-07: hours-old last known position -> fresh fix preferred; fallback embeds age in DB message only', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      final sixHoursAgo = DateTime.now().subtract(const Duration(hours: 6));

      // Part A: fresh fix available -> fresh fix preferred
      fakeGeo.lastKnownPosition = _makePosition(
        lat: 10.0001,
        lng: 76.0001,
        timestamp: sixHoursAgo,
      );
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      final freshInsert = fakeHttp.sosInserts.single.jsonBody as Map<String, dynamic>;
      expect(freshInsert['lat'], 12.9716);
      expect(freshInsert['lng'], 77.5946);
      expect(freshInsert['message'], 'Emergency SOS triggered');
      expect(fakeGeo.getLastKnownPositionCalls, 0);

      // Part B: fresh fix times out -> fallback embeds age in DB message (not in FCM body, no structured column)
      fakeHttp.requests.clear();
      fakeGeo.getCurrentPositionCalls = 0;
      fakeGeo.getLastKnownPositionCalls = 0;
      fakeGeo.currentPosition = null;
      fakeGeo.currentPositionError = TimeoutException('Fresh GPS timeout');

      await _invokeSendSOS(ctrl);

      final fallbackInsert = fakeHttp.sosInserts.single.jsonBody as Map<String, dynamic>;
      expect(fallbackInsert['lat'], 10.0001);
      expect(fallbackInsert['lng'], 76.0001);
      expect(
        fallbackInsert['message'],
        matches(RegExp(r'^Emergency SOS triggered \(Last known location: \d+m old\)$')),
      );
      expect(fallbackInsert.containsKey('location_age_seconds'), false);
      expect(fallbackInsert.containsKey('location_timestamp'), false);
      final fcmBody = fakeHttp.fcmCalls.single.jsonBody as Map<String, dynamic>;
      expect(fcmBody['data']['body'], contains('using cached location'));
      expect(fcmBody['data']['body'], isNot(contains('m old')));
    });

    test('SOS-08: permission denied forever or location off -> SOS still sends', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeGeo.permission = LocationPermission.deniedForever;
      fakeGeo.locationServiceEnabled = false;
      fakeGeo.currentPositionError = const PermissionDeniedException('Denied forever');
      fakeGeo.lastKnownPositionError = const PermissionDeniedException('Denied forever');

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      final inserted = fakeHttp.sosInserts.single.jsonBody as Map<String, dynamic>;
      expect(inserted['lat'], isNull);
      expect(inserted['lng'], isNull);
      expect(inserted['message'], 'Emergency SOS triggered (Location unavailable)');
      expect(fakeHttp.fcmCalls.length, 1);
    });

    test('SOS-09: logged out -> silent return (0 DB inserts, 0 pushes, no error)', () async {
      await Supabase.instance.client.auth.signOut(scope: SignOutScope.local);
      expect(Supabase.instance.client.auth.currentUser, isNull);

      final ctrl = ReceiverDashboardController();
      await ctrl.sendSOS();

      expect(fakeHttp.sosInserts.length, 0);
      expect(fakeHttp.fcmCalls.length, 0);
      expect(ctrl.isSendingSOS.value, false);
    });

    test('SOS-09b: expired/rejected JWT -> HTTP 401 hits generic SOS Failed catch path', () async {
      fakeHttp.sosInsertStatus = 401;
      fakeHttp.sosInsertErrorBody = jsonEncode({
        'code': 'PGRST301',
        'message': 'JWT expired',
      });
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.fcmCalls.length, 0);
      expect(ctrl.isSendingSOS.value, false);
    });

    test('SOS-10: 5 presses in 2s -> 1 incident while in-flight, 3 incidents when fast sequential', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeHttp.sosInsertDelay = const Duration(milliseconds: 250);
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();

      // Part A: 5 overlapping calls while first is in-flight -> deduped to 1
      await Future.wait([
        _invokeSendSOS(ctrl),
        Future.delayed(const Duration(milliseconds: 40), () => _invokeSendSOS(ctrl)),
        Future.delayed(const Duration(milliseconds: 80), () => _invokeSendSOS(ctrl)),
        Future.delayed(const Duration(milliseconds: 120), () => _invokeSendSOS(ctrl)),
        Future.delayed(const Duration(milliseconds: 160), () => _invokeSendSOS(ctrl)),
      ]);
      expect(fakeHttp.sosInserts.length, 1);

      // Part B: 3 rapid sequential calls inside 2s on fast network -> 3 incidents
      fakeHttp.requests.clear();
      fakeHttp.sosInsertDelay = Duration.zero;
      for (var i = 0; i < 3; i++) {
        await _invokeSendSOS(ctrl);
      }
      expect(fakeHttp.sosInserts.length, 3);
    });

    test('SOS-11: no network on insert, then network returns -> offline queue drains and notifies caregiver', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeHttp.sosInsertException = const SocketException('Failed host lookup');
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.fcmCalls.length, 0);

      fakeHttp.sosInsertException = null;
      fakeHttp.requests.clear();
      await ctrl.onAppResumed(force: true);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.fcmCalls.length, 1);
      final queued = CacheService.instance.get<List<dynamic>>(
        CacheService.userKey(_receiverId, 'pending_sos_queue'),
        fromJson: (raw) => raw is List ? raw : const [],
      );
      expect(queued, isNull);
    });

    test('SOS-11b: insert succeeds, push fails offline, then network returns -> push permanently lost', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeHttp.sendFcmException = const SocketException('Network unreachable during push');
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.fcmCalls.length, 1);

      fakeHttp.sendFcmException = null;
      fakeHttp.requests.clear();
      await ctrl.onAppResumed();

      expect(fakeHttp.fcmCalls.length, 0);
    });
  });

  group('SOS lifecycle bug fixes (BUG-01, BUG-02, BUG-03)', () {
    const alarmChannel = MethodChannel('eldercare/alarm');
    late List<MethodCall> alarmCalls;
    late bool mockIsAlarmActive;
    late List<String> mockPendingHandledSosIds;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      alarmCalls = [];
      mockIsAlarmActive = false;
      mockPendingHandledSosIds = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(alarmChannel, (MethodCall call) async {
        alarmCalls.add(call);
        switch (call.method) {
          case 'isAlarmActive':
            return mockIsAlarmActive;
          case 'getPendingHandledSosIds':
            return List<String>.from(mockPendingHandledSosIds);
          case 'clearPendingHandledSosIds':
            final ids = (call.arguments as Map?)?['ids'] as List<dynamic>? ?? [];
            mockPendingHandledSosIds.removeWhere((id) => ids.contains(id));
            return null;
          case 'stopActiveAlarm':
          case 'setForegroundSosActive':
          case 'openNotificationSettings':
            return null;
          default:
            return null;
        }
      });
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(alarmChannel, null);
      await EmergencyAlertService.stop();
      debugDefaultTargetPlatformOverride = null;
    });

    test('BUG-01: acknowledgeSOS stops native AlarmService("SOS") and marks sos_alerts handled=true', () async {
      final caregiverCtrl = CaregiverDashboardController();
      mockPendingHandledSosIds = ['sos-alert-001'];

      await caregiverCtrl.acknowledgeSOS('sos-alert-001');

      final stopCalls = alarmCalls
          .where((c) => c.method == 'stopActiveAlarm')
          .toList();
      expect(stopCalls.length, 1);
      expect((stopCalls.single.arguments as Map)['alarmId'], 'SOS');

      final fgCalls = alarmCalls
          .where((c) => c.method == 'setForegroundSosActive')
          .toList();
      expect(fgCalls.isNotEmpty, true);
      expect((fgCalls.last.arguments as Map)['active'], false);

      expect(fakeHttp.sosPatches.length, 1);
      expect(fakeHttp.sosPatches.single.uri.query, contains('id=eq.sos-alert-001'));
      expect(fakeHttp.sosPatches.single.jsonBody, {'handled': true});
      expect(mockPendingHandledSosIds, isEmpty);
    });

    test('BUG-01: EmergencyAlertService.trigger yields to active native AlarmService instead of dual siren', () async {
      mockIsAlarmActive = true;

      await EmergencyAlertService.trigger();

      expect(EmergencyAlertService.isPlaying, true);
      expect(
        alarmCalls.any((c) => c.method == 'isAlarmActive' && (c.arguments as Map)['alarmId'] == 'SOS'),
        true,
      );
      expect(
        alarmCalls.any((c) => c.method == 'setForegroundSosActive' && (c.arguments as Map)['active'] == true),
        false,
      );

      await EmergencyAlertService.stop();
      expect(EmergencyAlertService.isPlaying, false);
      expect(
        alarmCalls.any((c) => c.method == 'stopActiveAlarm' && (c.arguments as Map)['alarmId'] == 'SOS'),
        true,
      );
    });

    test('BUG-02: sendSOS propagates sos_alert_id, receiver_name, and location status in FCM payload', () async {
      fakeHttp.careLinks = [
        {'caregiver_id': _caregiver1},
      ];
      fakeHttp.sosInsertedId = 'sos-uuid-42';
      fakeGeo.currentPosition = _makePosition(
        lat: 12.9716,
        lng: 77.5946,
        timestamp: DateTime.now(),
      );

      final ctrl = ReceiverDashboardController();
      ctrl.userName.value = 'Alice';
      await _invokeSendSOS(ctrl);

      expect(fakeHttp.sosInserts.length, 1);
      expect(fakeHttp.sosInserts.single.uri.queryParameters['select'], 'id');

      expect(fakeHttp.fcmCalls.length, 1);
      final fcmData = (fakeHttp.fcmCalls.single.jsonBody as Map<String, dynamic>)['data']
          as Map<String, dynamic>;
      expect(fcmData['type'], 'sos');
      expect(fcmData['sos_alert_id'], 'sos-uuid-42');
      expect(fcmData['receiver_name'], 'Alice');
      expect(fcmData['has_location'], 'true');
      expect(fcmData['title'], 'SOS from Alice');
      expect(fcmData['body'], contains('Alice'));
    });

    test('BUG-02: fetchUnhandledSOS flushes pending handled SOS IDs before checking unhandled alerts', () async {
      mockPendingHandledSosIds = ['sos-offline-99'];
      fakeHttp.unhandledSosRows = [];

      final caregiverCtrl = CaregiverDashboardController();
      caregiverCtrl.receiverId.value = _receiverId;

      await caregiverCtrl.fetchUnhandledSOS();

      expect(fakeHttp.sosPatches.length, 1);
      // Phase 6 batches pending handled SOS IDs into a single `.inFilter('id', pendingIds)` PATCH.
      expect(
        Uri.decodeComponent(fakeHttp.sosPatches.single.uri.query),
        contains('id=in.("sos-offline-99")'),
      );
      expect(fakeHttp.sosPatches.single.jsonBody, {'handled': true});
      expect(mockPendingHandledSosIds, isEmpty);
      expect(EmergencyAlertService.isPlaying, false);
    });

    test('acknowledgeSOS returns false and preserves pending ID when RLS/DB updates 0 rows', () async {
      fakeHttp.simulateEmptySosPatch = true;
      mockPendingHandledSosIds = ['sos-rls-blocked'];

      final caregiverCtrl = CaregiverDashboardController();
      final ok = await caregiverCtrl.acknowledgeSOS('sos-rls-blocked');

      expect(ok, false);
      expect(mockPendingHandledSosIds, ['sos-rls-blocked']);
    });

    test('acknowledgeAllSOS marks multiple backlog SOS alerts handled and clears pending IDs', () async {
      mockPendingHandledSosIds = ['sos-1', 'sos-2'];
      final caregiverCtrl = CaregiverDashboardController();

      final ok = await caregiverCtrl.acknowledgeAllSOS(['sos-1', 'sos-2', 'sos-3']);

      expect(ok, true);
      expect(fakeHttp.sosPatches.length, 1);
      expect(fakeHttp.sosPatches.single.uri.query, contains('id=in.'));
      expect(fakeHttp.sosPatches.single.jsonBody, {'handled': true});
      expect(mockPendingHandledSosIds, isEmpty);
    });

    test('formatSosTimestamp and isSosAlertOld distinguish live vs stale SOS alerts', () {
      final now = DateTime(2026, 12, 25, 14, 55);
      expect(
        CaregiverDashboardController.isSosAlertOld(
          now.subtract(const Duration(minutes: 5)).toUtc().toIso8601String(),
          now,
        ),
        false,
      );
      expect(
        CaregiverDashboardController.isSosAlertOld(
          now.subtract(const Duration(hours: 2)).toUtc().toIso8601String(),
          now,
        ),
        true,
      );
      expect(
        CaregiverDashboardController.formatSosTimestamp(
          now.subtract(const Duration(hours: 2)).toUtc().toIso8601String(),
          now,
        ),
        contains('2h ago'),
      );
    });

    testWidgets('BUG-03: Caregiver notification-off banner renders when disabled and opens notification settings', (tester) async {
      final caregiverCtrl = CaregiverDashboardController();
      caregiverCtrl.notificationsGranted.value = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Obx(() {
              if (caregiverCtrl.notificationsGranted.value) {
                return const SizedBox.shrink();
              }
              return const CaregiverNotificationsDisabledBanner();
            }),
          ),
        ),
      );

      expect(find.text('Notifications are off'), findsOneWidget);
      expect(find.text('Enable'), findsOneWidget);

      await tester.tap(find.text('Enable'));
      await tester.pump();
      expect(alarmCalls.any((c) => c.method == 'openNotificationSettings'), true);

      caregiverCtrl.notificationsGranted.value = true;
      await tester.pump();
      expect(find.text('Notifications are off'), findsNothing);

      // Restore platform override before testWidgets invariant check runs.
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
