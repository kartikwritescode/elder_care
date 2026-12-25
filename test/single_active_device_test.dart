import 'package:elder_care/core/config/app_config.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/device_identity_service.dart';
import 'package:elder_care/core/services/notification_service.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    DeviceIdentityService.resetCacheForTest();
    await CacheService.instance.init();
  });

  group('DeviceIdentityService — UUID v4 persistence', () {
    test('generates valid RFC-4122 UUID v4 and reuses persisted ID', () async {
      final prefs = await SharedPreferences.getInstance();
      final first = await DeviceIdentityService.getOrCreateDeviceId(
        prefs: prefs,
        mirrorToNative: false,
      );
      final second = await DeviceIdentityService.getOrCreateDeviceId(
        prefs: prefs,
        mirrorToNative: false,
      );

      expect(DeviceIdentityService.isValidUuidV4(first), isTrue);
      expect(second, equals(first));
      expect(prefs.getString(DeviceIdentityService.storageKey), equals(first));
    });

    test('survives CacheService.clearUserCache and CacheService.clearAll', () async {
      final prefs = await SharedPreferences.getInstance();
      final deviceId = await DeviceIdentityService.getOrCreateDeviceId(
        prefs: prefs,
        mirrorToNative: false,
      );

      await CacheService.instance.set(
        CacheService.userKey('user-123', 'fcm_token'),
        'token-abc',
      );
      await CacheService.instance.clearUserCache('user-123');
      await CacheService.instance.clearAll();

      expect(prefs.getString(DeviceIdentityService.storageKey), equals(deviceId));
      expect(
        CacheService.instance.get<String>(
          CacheService.userKey('user-123', 'fcm_token'),
        ),
        isNull,
      );
    });

    test('replaces invalid stored value with a fresh UUID v4', () async {
      SharedPreferences.setMockInitialValues({
        DeviceIdentityService.storageKey: 'not-a-uuid',
      });
      final prefs = await SharedPreferences.getInstance();
      final regenerated = await DeviceIdentityService.getOrCreateDeviceId(
        prefs: prefs,
        mirrorToNative: false,
      );

      expect(DeviceIdentityService.isValidUuidV4(regenerated), isTrue);
      expect(regenerated, isNot('not-a-uuid'));
    });
  });

  group('NotificationService — guarded single-device token clearing', () {
    test('calls release_active_device_and_token RPC first and skips legacy fallback', () async {
      String? releasedDeviceId;
      var legacyCalled = false;

      final cleared = await NotificationService.clearServerTokenWithAdapters(
        userId: 'user-1',
        deviceId: '11111111-1111-4111-8111-111111111111',
        cachedToken: 'fcm-tok-a',
        releaseRpc: (id) async {
          releasedDeviceId = id;
          return true;
        },
        legacyConditionalClear: (uid, expectedToken) async {
          legacyCalled = true;
        },
      );

      expect(cleared, isTrue);
      expect(releasedDeviceId, '11111111-1111-4111-8111-111111111111');
      expect(legacyCalled, isFalse);
    });

    test('falls back to conditional legacy clear when RPC is missing and cachedToken is known', () async {
      String? fallbackUid;
      String? fallbackToken;

      final cleared = await NotificationService.clearServerTokenWithAdapters(
        userId: 'user-1',
        deviceId: '11111111-1111-4111-8111-111111111111',
        cachedToken: 'fcm-tok-a',
        releaseRpc: (_) async {
          throw const PostgrestException(
            message: 'Could not find the function',
            code: 'PGRST202',
          );
        },
        legacyConditionalClear: (uid, expectedToken) async {
          fallbackUid = uid;
          fallbackToken = expectedToken;
        },
      );

      expect(cleared, isTrue);
      expect(fallbackUid, 'user-1');
      expect(fallbackToken, 'fcm-tok-a');
    });

    test('does NOT unconditionally clear server token when RPC is missing and cachedToken is null', () async {
      var legacyCalled = false;

      final cleared = await NotificationService.clearServerTokenWithAdapters(
        userId: 'user-1',
        deviceId: '11111111-1111-4111-8111-111111111111',
        cachedToken: null,
        releaseRpc: (_) async {
          throw const PostgrestException(
            message: 'function does not exist',
            code: '42883',
          );
        },
        legacyConditionalClear: (_, __) async {
          legacyCalled = true;
        },
      );

      expect(cleared, isFalse);
      expect(legacyCalled, isFalse);
    });

    test('rethrows non-schema PostgrestException errors from release RPC', () async {
      expect(
        () => NotificationService.clearServerTokenWithAdapters(
          userId: 'user-1',
          deviceId: '11111111-1111-4111-8111-111111111111',
          cachedToken: 'fcm-tok-a',
          releaseRpc: (_) async {
            throw const PostgrestException(
              message: 'permission denied',
              code: '42501',
            );
          },
          legacyConditionalClear: (_, __) async {},
        ),
        throwsA(isA<PostgrestException>()),
      );
    });
  });

  group('AuthController & UserModel — superseded active_device_id detection', () {
    test('detects superseded device case-insensitively and ignores null/empty remote ID', () {
      const local = '11111111-1111-4111-8111-111111111111';

      expect(
        AuthController.isSupersededByAnotherDevice(
          remoteActiveDeviceId: null,
          localDeviceId: local,
        ),
        isFalse,
      );
      expect(
        AuthController.isSupersededByAnotherDevice(
          remoteActiveDeviceId: '   ',
          localDeviceId: local,
        ),
        isFalse,
      );
      expect(
        AuthController.isSupersededByAnotherDevice(
          remoteActiveDeviceId: local.toUpperCase(),
          localDeviceId: local,
        ),
        isFalse,
      );
      expect(
        AuthController.isSupersededByAnotherDevice(
          remoteActiveDeviceId: '22222222-2222-4222-8222-222222222222',
          localDeviceId: local,
        ),
        isTrue,
      );
    });

    test('UserModel preserves active_device_id through JSON serialization', () {
      final model = UserModel.fromJson({
        'id': 'u-1',
        'full_name': 'Test User',
        'role': 'caregiver',
        'active_device_id': '11111111-1111-4111-8111-111111111111',
      });

      expect(model.activeDeviceId, '11111111-1111-4111-8111-111111111111');
      expect(
        model.toJson()['active_device_id'],
        '11111111-1111-4111-8111-111111111111',
      );
    });
  });

  group('ReceiverDashboardController — unauthenticated SOS fallback', () {
    test('formats emergency fallback message with configured number', () {
      final msg = ReceiverDashboardController.unauthenticatedSosMessage();
      expect(msg, contains(AppConfig.emergencyNumber));
      expect(msg.toLowerCase(), contains('sign in'));
    });
  });
}
