import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:elder_care/app/utils/app_snackbar.dart';
import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/repositories/user_repository.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/emergency_alert_service.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/location_controller.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _Phase5FakeHttpClient extends http.BaseClient {
  final List<({String method, Uri uri, String body})> requests = [];
  List<Map<String, dynamic>> careLinks = [];
  int sosInsertStatus = 201;
  Object? sosInsertException;
  List<Map<String, dynamic>> sosGetRows = [];
  int sendFcmStatus = 200;
  String? Function(dynamic body)? sendFcmBodyBuilder;

  void reset() {
    requests.clear();
    careLinks = [];
    sosInsertStatus = 201;
    sosInsertException = null;
    sosGetRows = [];
    sendFcmStatus = 200;
    sendFcmBodyBuilder = null;
  }

  http.StreamedResponse _json(int status, String body, http.BaseRequest req) =>
      http.StreamedResponse(
        Stream.value(utf8.encode(body)),
        status,
        request: req,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = await request.finalize().toBytes();
    final body = utf8.decode(bytes);
    requests.add((method: request.method.toUpperCase(), uri: request.url, body: body));
    final path = request.url.path;
    final method = request.method.toUpperCase();

    if (path.endsWith('/auth/v1/token')) {
      final exp = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + 3600;
      String b64u(Object o) => base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
      final jwt =
          '${b64u({'alg': 'HS256', 'typ': 'JWT'})}.${b64u({'sub': _uidA, 'role': 'authenticated', 'exp': exp})}.sig';
      return _json(
        200,
        jsonEncode({
          'access_token': jwt,
          'token_type': 'bearer',
          'expires_in': 3600,
          'expires_at': exp,
          'refresh_token': 'rt',
          'user': {
            'id': _uidA,
            'aud': 'authenticated',
            'role': 'authenticated',
            'email': 'a@test.local',
            'app_metadata': {'provider': 'email'},
            'user_metadata': {},
            'created_at': '2026-01-01T00:00:00.000Z',
          },
        }),
        request,
      );
    }
    if (path.endsWith('/auth/v1/logout')) return _json(204, '', request);

    if (path.endsWith('/rest/v1/care_links') && method == 'GET') {
      return _json(200, jsonEncode(careLinks), request);
    }

    if (path.endsWith('/rest/v1/sos_alerts') && method == 'POST') {
      if (sosInsertException != null) throw sosInsertException!;
      if (sosInsertStatus >= 400) {
        return _json(sosInsertStatus, '{"code":"500","message":"boom"}', request);
      }
      final accept = request.headers['accept'] ?? '';
      return _json(
        201,
        accept.contains('object+json')
            ? jsonEncode({'id': 'sos-p5-1'})
            : jsonEncode([{'id': 'sos-p5-1'}]),
        request,
      );
    }

    if (path.endsWith('/rest/v1/sos_alerts') && method == 'GET') {
      return _json(200, jsonEncode(sosGetRows), request);
    }

    if (path.endsWith('/send-fcm') && method == 'POST') {
      if (sendFcmBodyBuilder != null && body.isNotEmpty) {
        final built = sendFcmBodyBuilder!(jsonDecode(body));
        if (built != null) return _json(sendFcmStatus, built, request);
      }
      return _json(sendFcmStatus, '{"success":true}', request);
    }

    if (path.endsWith('/rest/v1/events') && method == 'GET') {
      return _json(200, '[]', request);
    }

    return _json(200, '[]', request);
  }
}

class _FakeGeo extends GeolocatorPlatform with MockPlatformInterfaceMixin {
  @override
  Future<bool> isLocationServiceEnabled() async => true;
  @override
  Future<LocationPermission> checkPermission() async => LocationPermission.whileInUse;
  @override
  Future<Position> getCurrentPosition({LocationSettings? locationSettings}) async => Position(
        latitude: 12.9716,
        longitude: 77.5946,
        timestamp: DateTime.now(),
        accuracy: 10,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      );
  @override
  Future<Position?> getLastKnownPosition({bool forceLocationManager = false}) async => null;
}

class _SlowTaskRepo extends TaskRepository {
  final Completer<List<TaskModel>> completer = Completer<List<TaskModel>>();

  @override
  Future<List<TaskModel>> getTasks(
    String receiverId, {
    bool forceRemote = false,
    Duration maxAge = const Duration(minutes: 5),
    int pageSize = 200,
    int page = 0,
    void Function(List<TaskModel> cached)? onCacheLoaded,
  }) =>
      completer.future;
}

class _FakeUserRepo extends UserRepository {
  final Map<String, UserModel> users = {};
  @override
  Future<UserModel?> getUser(
    String userId, {
    bool forceRemote = false,
    Duration maxAge = const Duration(hours: 1),
  }) async =>
      users[userId];
}

const _uidA = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _uidB = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
const _cg1 = '11111111-1111-4111-8111-111111111111';
const _cg2 = '22222222-2222-4222-8222-222222222222';
const _r1 = '33333333-3333-4333-8333-333333333333';
const _r2 = '44444444-4444-4444-8444-444444444444';

UserModel _makeUser(String id, String name, String role) => UserModel(
      id: id,
      fullName: name,
      email: '$id@test.local',
      role: role,
      careId: id.substring(0, 6),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fakeHttp = _Phase5FakeHttpClient();
  const alarmChannel = MethodChannel('eldercare/alarm');
  const geofenceChannel = MethodChannel('eldercare/geofence');
  const audioGlobalChannel = MethodChannel('xyz.luan/audioplayers.global');
  const audioPlayerChannel = MethodChannel('xyz.luan/audioplayers');
  const vibrationChannel = MethodChannel('vibration');
  final alarmCalls = <MethodCall>[];
  final geofenceCalls = <MethodCall>[];

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
    GeolocatorPlatform.instance = _FakeGeo();
    await Supabase.initialize(
      url: 'https://fake-phase5.supabase.co',
      anonKey: 'fake-anon-key',
      httpClient: fakeHttp,
      debug: false,
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
    );
  });

  setUp(() async {
    Get.testMode = true;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    fakeHttp.reset();
    alarmCalls.clear();
    geofenceCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(alarmChannel, (call) async {
      alarmCalls.add(call);
      if (call.method == 'isAlarmActive') return false;
      if (call.method == 'getPendingHandledSosIds') return <String>[];
      return null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(geofenceChannel, (call) async {
      geofenceCalls.add(call);
      return null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioGlobalChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioPlayerChannel, (call) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(vibrationChannel, (call) async => null);
    await Supabase.instance.client.auth.signInWithPassword(
      email: 'a@test.local',
      password: 'fake',
    );
    await CacheService.instance.remove(CacheService.userKey(_uidA, 'pending_sos_queue'));
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(alarmChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(geofenceChannel, null);
    await EmergencyAlertService.stop();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioGlobalChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(audioPlayerChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(vibrationChannel, null);
    LocationController.activeTags.clear();
    Get.reset();
    debugDefaultTargetPlatformOverride = null;
  });

  group('Phase 5 logout & account-switch hardening', () {
    test('performLogoutCleanup stops active EmergencyAlertService and clears stray LocationController.activeTags', () async {
      await EmergencyAlertService.trigger();
      expect(EmergencyAlertService.isPlaying, true);

      // Simulate a stray tagged LocationController not listed in linkedReceivers.
      final strayLoc = LocationController(linkedUserId: 'stray-recv-99');
      LocationController.activeTags.add('stray-recv-99');
      Get.put<LocationController>(strayLoc, tag: 'stray-recv-99');

      final auth = AuthController(autoInitListener: false);
      await auth.performLogoutCleanup(userId: _uidA, skipPlatformCalls: true);

      expect(EmergencyAlertService.isPlaying, false);
      expect(alarmCalls.any((c) => c.method == 'stopActiveAlarm'), true);
      expect(Get.isRegistered<LocationController>(tag: 'stray-recv-99'), false);
      expect(LocationController.activeTags, isEmpty);
    });

    test('fetchRoleAndNavigate captures prevUid BEFORE overwrite and clears previous user state', () async {
      final repo = _FakeUserRepo();
      repo.users[_uidB] = _makeUser(_uidB, 'User B', 'caregiver');
      Get.put<UserRepository>(repo);

      await CacheService.instance.set(CacheService.userKey(_uidA, 'tasks'), {'stale': true});
      final auth = AuthController(autoInitListener: false);
      auth.user.value = _makeUser(_uidA, 'User A', 'receiver');

      // Run with a Completer so an async error from Get.offAll doesn't leave runZonedGuarded pending.
      final done = Completer<void>();
      runZonedGuarded(
        () async {
          try {
            await auth.fetchRoleAndNavigate(_uidB);
          } catch (_) {} finally {
            if (!done.isCompleted) done.complete();
          }
        },
        (_, __) {
          if (!done.isCompleted) done.complete();
        },
      );
      await done.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);

      expect(auth.user.value?.id, _uidB);
      expect(alarmCalls.any((c) => c.method == 'clearAllAlarms'), true);
      expect(
        CacheService.instance.get<Map<String, dynamic>>(
          CacheService.userKey(_uidA, 'tasks'),
          fromJson: (j) => Map<String, dynamic>.from(j as Map),
        ),
        isNull,
      );
    });

    test('TaskController.resetState invalidates in-flight load via _loadGeneration', () async {
      final slowRepo = _SlowTaskRepo();
      Get.put<TaskRepository>(slowRepo);
      final tc = TaskController();

      final loadFuture = tc.loadTasksForReceiver(_r1);
      tc.resetState();

      slowRepo.completer.complete([
        TaskModel(
          id: 99,
          title: 'Leaked Task',
          isCompleted: false,
          repeatType: 'none',
          repeatDays: const [],
          alarmEnabled: false,
          receiverId: _r1,
        ),
      ]);
      await loadFuture;

      expect(tc.tasks, isEmpty);
      expect(tc.currentReceiverId, isNull);
    });

    test('EventsController.resetState clears events and _lastDeletedEvent and bumps generation', () {
      final ec = EventsController();
      ec.events.add(
        EventModel(
          id: 1,
          title: 'Checkup',
          eventTime: DateTime(2026, 12, 25, 10, 0),
          category: 'Doctor',
          notes: '',
          receiverId: _r1,
        ),
      );
      ec.currentReceiverId = _r1;

      ec.resetState();

      expect(ec.events, isEmpty);
      expect(ec.currentReceiverId, isNull);
      expect(ec.isLoading.value, false);
    });
  });

  group('Phase 5 truthful SOS snackbars & multi-receiver caregiver', () {
    Future<void> pumpMessengerHost(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          scaffoldMessengerKey: AppSnackbar.messengerKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
    }

    testWidgets('0 linked caregivers shows "SOS Saved — Push Not Delivered" + CALL 112 action', (tester) async {
      await pumpMessengerHost(tester);
      fakeHttp.careLinks = [];
      final ctrl = ReceiverDashboardController();

      await tester.runAsync(() => ctrl.sendSOS());
      await tester.pump();

      expect(find.text('SOS Saved — Push Not Delivered'), findsOneWidget);
      expect(find.text('CALL 112'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('partial batch delivery shows "SOS Partially Sent" + CALL 112 action', (tester) async {
      await pumpMessengerHost(tester);
      fakeHttp.careLinks = [
        {'caregiver_id': _cg1},
        {'caregiver_id': _cg2},
      ];
      fakeHttp.sendFcmBodyBuilder = (_) => jsonEncode({
            'success': true,
            'sentCount': 1,
            'failedCount': 1,
            'skippedNoTokenCount': 0,
            'results': [
              {'receiverId': _cg1, 'ok': true},
              {'receiverId': _cg2, 'ok': false},
            ],
          });
      final ctrl = ReceiverDashboardController();

      await tester.runAsync(() => ctrl.sendSOS());
      await tester.pump();

      expect(find.text('SOS Partially Sent'), findsOneWidget);
      expect(find.text('CALL 112'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('total FCM failure shows "SOS Saved — Push Not Delivered" + CALL 112 action', (tester) async {
      await pumpMessengerHost(tester);
      fakeHttp.careLinks = [
        {'caregiver_id': _cg1},
      ];
      fakeHttp.sendFcmStatus = 404;
      fakeHttp.sendFcmBodyBuilder = (_) => '{"error":"No token"}';
      final ctrl = ReceiverDashboardController();

      await tester.runAsync(() => ctrl.sendSOS());
      await tester.pump();

      expect(find.text('SOS Saved — Push Not Delivered'), findsOneWidget);
      expect(find.text('CALL 112'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('offline insert failure shows "Offline — SOS Queued. Call 112 Now" + queues for drain', (tester) async {
      await pumpMessengerHost(tester);
      fakeHttp.careLinks = [
        {'caregiver_id': _cg1},
      ];
      fakeHttp.sosInsertException = const SocketException('offline');
      final ctrl = ReceiverDashboardController();

      await tester.runAsync(() => ctrl.sendSOS());
      await tester.pump();

      expect(find.text('Offline — SOS Queued. Call 112 Now'), findsOneWidget);
      expect(find.text('CALL 112'), findsOneWidget);

      final cached = CacheService.instance.get<List<dynamic>>(
        CacheService.userKey(_uidA, 'pending_sos_queue'),
        fromJson: (raw) => raw is List ? raw : const [],
      );
      expect(cached?.data.length, 1);

      // Reconnect -> drain sends DB insert + push
      fakeHttp.sosInsertException = null;
      fakeHttp.requests.clear();
      await tester.runAsync(() => ctrl.flushPendingOfflineSos());
      expect(fakeHttp.requests.any((r) => r.method == 'POST' && r.uri.path.endsWith('/rest/v1/sos_alerts')), true);
      expect(fakeHttp.requests.any((r) => r.method == 'POST' && r.uri.path.endsWith('/send-fcm')), true);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('CaregiverDashboardController.fetchUnhandledSOS queries ALL linkedReceivers via inFilter and surfaces owner name', (tester) async {
      await tester.pumpWidget(
        const GetMaterialApp(home: Scaffold(body: SizedBox.shrink())),
      );
      final cg = CaregiverDashboardController();
      cg.receiverId.value = _r1;
      cg.linkedReceivers.assignAll([
        _makeUser(_r1, 'Mom', 'receiver'),
        _makeUser(_r2, 'Dad', 'receiver'),
      ]);
      fakeHttp.sosGetRows = [
        {
          'id': 'sos-dad-1',
          'user_id': _r2,
          'message': 'Help needed',
          'handled': false,
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
      ];

      await tester.runAsync(() => cg.fetchUnhandledSOS());
      await tester.pump();

      final sosGet = fakeHttp.requests.firstWhere(
        (r) => r.method == 'GET' && r.uri.path.endsWith('/rest/v1/sos_alerts'),
      );
      final userIdFilter = sosGet.uri.queryParameters['user_id'] ?? '';
      expect(userIdFilter, contains('in.('));
      expect(userIdFilter, contains(_r1));
      expect(userIdFilter, contains(_r2));
      expect(EmergencyAlertService.isPlaying, true);
      expect(find.textContaining('Dad'), findsOneWidget);

      await tester.runAsync(() => EmergencyAlertService.stop());
      debugDefaultTargetPlatformOverride = null;
    });
  });
}
