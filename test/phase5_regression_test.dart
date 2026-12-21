import 'dart:io';

import 'package:elder_care/app/utils/battery_utils.dart';
import 'package:elder_care/app/utils/constants.dart';
import 'package:elder_care/app/widgets/app_cached_image.dart';
import 'package:elder_care/core/models/user_model.dart';
import 'package:elder_care/core/services/app_image_cache_manager.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/cloudinary_service.dart';
import 'package:elder_care/core/services/emergency_alert_service.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    Get.testMode = true;
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  tearDown(() {
    Get.reset();
  });

  group('AppImageCacheManager.getStableCacheKey (P2-01)', () {
    test('strips known volatile auth/signature params while keeping non-auth params', () {
      const signed =
          'https://example.supabase.co/storage/v1/object/sign/avatars/a.jpg?token=secret&expires=999&sig=xyz&width=200';
      expect(
        AppImageCacheManager.getStableCacheKey(signed),
        'https://example.supabase.co/storage/v1/object/sign/avatars/a.jpg?width=200',
      );
    });

    test('preserves DiceBear seed query param so distinct avatars do not collide', () {
      const urlA = 'https://api.dicebear.com/6.x/pixel-art/png?seed=user-a';
      const urlB = 'https://api.dicebear.com/6.x/pixel-art/png?seed=user-b';

      final keyA = AppImageCacheManager.getStableCacheKey(urlA);
      final keyB = AppImageCacheManager.getStableCacheKey(urlB);

      expect(keyA, urlA);
      expect(keyB, urlB);
      expect(keyA, isNot(keyB));
    });

    test('strips AWS S3 signature parameters case-insensitively', () {
      const s3 =
          'https://bucket.s3.amazonaws.com/img.png?X-Amz-Algorithm=AWS4&X-Amz-Signature=deadbeef&v=2';
      expect(
        AppImageCacheManager.getStableCacheKey(s3),
        'https://bucket.s3.amazonaws.com/img.png?v=2',
      );
    });
  });

  group('CloudinaryService.extractPublicId', () {
    const cloud = constants.cloudName;

    test('extracts public_id from versioned and folder-prefixed URLs', () {
      expect(
        CloudinaryService.extractPublicId(
          'https://res.cloudinary.com/$cloud/image/upload/v1712345678/elder_care/avatars/u1/pic.jpg',
        ),
        'elder_care/avatars/u1/pic',
      );
      expect(
        CloudinaryService.extractPublicId(
          'https://res.cloudinary.com/$cloud/image/upload/legacy_avatar.png',
        ),
        'legacy_avatar',
      );
    });

    test('rejects third-party, HTTP, empty, null, or wrong-cloud URLs', () {
      expect(CloudinaryService.extractPublicId(null), isNull);
      expect(CloudinaryService.extractPublicId(''), isNull);
      expect(
        CloudinaryService.extractPublicId(
          'https://api.dicebear.com/6.x/pixel-art/png?seed=123',
        ),
        isNull,
      );
      expect(
        CloudinaryService.extractPublicId(
          'https://res.cloudinary.com/other_cloud/image/upload/v1/a.png',
        ),
        isNull,
      );
      expect(
        CloudinaryService.extractPublicId(
          'http://res.cloudinary.com/$cloud/image/upload/v1/a.png',
        ),
        isNull,
      );
      expect(
        CloudinaryService.extractPublicId(
          'https://res.cloudinary.com/$cloud/raw/private/a.png',
        ),
        isNull,
      );
    });
  });

  group('BatteryStyle unified thresholds', () {
    test('returns consistent colors and icons across boundary levels', () {
      expect(BatteryStyle.colorForLevel(10), Colors.red);
      expect(BatteryStyle.colorForLevel(20), Colors.red);
      expect(BatteryStyle.colorForLevel(21), Colors.orange);
      expect(BatteryStyle.colorForLevel(40), Colors.orange);
      expect(BatteryStyle.colorForLevel(41), Colors.green);
      expect(BatteryStyle.colorForLevel(100), Colors.green);

      expect(BatteryStyle.iconForState(15, isCharging: false), Icons.battery_alert);
      expect(BatteryStyle.iconForState(15, isCharging: true), Icons.battery_charging_full);
      expect(BatteryStyle.iconForState(75, isCharging: false), Icons.battery_full);
    });
  });

  group('EmergencyAlertService guard & safe stop', () {
    test('exposes bounded maxAlertDuration and handles idle stop cleanly', () async {
      expect(EmergencyAlertService.maxAlertDuration, const Duration(minutes: 2));
      expect(EmergencyAlertService.isPlaying, false);
      await EmergencyAlertService.stop();
      expect(EmergencyAlertService.isPlaying, false);
    });
  });

  group('AuthController.performLogoutCleanup concurrency guard', () {
    test('concurrent cleanup invocations complete safely and clear state', () async {
      const uid = 'concurrent_uid';
      await CacheService.instance.set(CacheService.userKey(uid, 'profile'), {'id': uid});

      final auth = Get.put(AuthController(autoInitListener: false));
      auth.user.value = UserModel(id: uid, fullName: 'Bob', role: 'caregiver');
      auth.isPasswordRecovery.value = true;

      await Future.wait([
        auth.performLogoutCleanup(userId: uid, skipPlatformCalls: true),
        auth.performLogoutCleanup(userId: uid, skipPlatformCalls: true),
      ]);

      expect(auth.user.value, isNull);
      expect(auth.isPasswordRecovery.value, false);
      expect(CacheService.instance.get(CacheService.userKey(uid, 'profile')), isNull);
    });
  });

  group('AppCachedAvatar non-blocking localFile handling', () {
    testWidgets('renders without calling existsSync crash on missing file', (tester) async {
      final missingFile = File('C:/definitely_does_not_exist_12345/avatar.png');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppCachedAvatar(
              localFile: missingFile,
              radius: 28,
              iconFallback: Icons.person,
            ),
          ),
        ),
      );

      expect(find.byType(AppCachedAvatar), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
    });
  });
}
