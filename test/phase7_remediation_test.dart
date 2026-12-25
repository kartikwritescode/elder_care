import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/services/app_logger.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/core/services/consent_service.dart';
import 'package:elder_care/core/services/crash_reporter.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/chat/controllers/chat_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
    AppLogger.resetCrashlyticsDedupForTest();
  });

  group('CrashReporter & AppLogger PII scrubbing and dedup', () {
    test('formatScrubbedFlutterError redacts email, coords, and phone from error & context', () {
      final details = FlutterErrorDetails(
        exception: Exception('Failed for alice@example.com at 28.6139, 77.2090'),
        context: ErrorDescription('sending to +91 9876543210'),
      );

      final scrubbed = CrashReporter.formatScrubbedFlutterError(details);
      expect(scrubbed.error, contains('[REDACTED_EMAIL]'));
      expect(scrubbed.error, contains('[REDACTED_COORDS]'));
      expect(scrubbed.error.contains('alice@example.com'), isFalse);
      expect(scrubbed.reason, contains('[REDACTED_PHONE]'));
      expect(scrubbed.reason!.contains('9876543210'), isFalse);
    });

    test('shouldForwardToCrashlytics deduplicates repeated keys within window', () {
      final t0 = DateTime(2026, 12, 25, 12, 0, 0);
      expect(
        AppLogger.shouldForwardToCrashlytics('w:Tag:123', now: t0),
        isTrue,
      );
      expect(
        AppLogger.shouldForwardToCrashlytics(
          'w:Tag:123',
          now: t0.add(const Duration(seconds: 30)),
        ),
        isFalse,
      );
      expect(
        AppLogger.shouldForwardToCrashlytics(
          'w:Tag:123',
          now: t0.add(const Duration(seconds: 61)),
        ),
        isTrue,
      );
      expect(
        AppLogger.shouldForwardToCrashlytics('w:Tag:456', now: t0),
        isTrue,
      );
    });
  });

  group('Chat privacy & retry idempotency', () {
    test('buildPrivacySafePushBody omits plaintext chat content', () {
      expect(
        ChatController.buildPrivacySafePushBody('Alice'),
        'New message from Alice',
      );
      expect(
        ChatController.buildPrivacySafePushBody('Someone'),
        'New message in ElderCare',
      );
      expect(
        ChatController.buildPrivacySafePushBody('   '),
        'New message in ElderCare',
      );
    });

    test('generateClientMessageId creates valid distinct UUIDv4 strings', () {
      final uuidRe = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      final id1 = ChatController.generateClientMessageId();
      final id2 = ChatController.generateClientMessageId();
      expect(uuidRe.hasMatch(id1), isTrue);
      expect(uuidRe.hasMatch(id2), isTrue);
      expect(id1, isNot(id2));
    });
  });

  group('TaskModel dosage & instructions caps', () {
    test('caps dosage at 120 and instructions at 500 chars in toMap/toUpdateMap', () {
      final task = TaskModel(
        receiverId: 'rx-1',
        title: 'BP Med',
        dosage: 'd' * 200,
        instructions: 'i' * 800,
      );

      final insertMap = task.toMap();
      final updateMap = task.toUpdateMap();
      expect((insertMap['dosage'] as String).length, TaskModel.maxDosageLength);
      expect(
        (insertMap['instructions'] as String).length,
        TaskModel.maxInstructionsLength,
      );
      expect((updateMap['dosage'] as String).length, TaskModel.maxDosageLength);
      expect(
        (updateMap['instructions'] as String).length,
        TaskModel.maxInstructionsLength,
      );
    });
  });

  group('AuthController.requiresRecentReauth', () {
    test('enforces 15-minute re-authentication window before account deletion', () {
      final now = DateTime.utc(2026, 12, 25, 12, 0, 0);
      expect(AuthController.requiresRecentReauth(null, now), isTrue);
      expect(
        AuthController.requiresRecentReauth(
          now.subtract(const Duration(minutes: 10)),
          now,
        ),
        isFalse,
      );
      expect(
        AuthController.requiresRecentReauth(
          now.subtract(const Duration(minutes: 15)),
          now,
        ),
        isFalse,
      );
      expect(
        AuthController.requiresRecentReauth(
          now.subtract(const Duration(minutes: 16)),
          now,
        ),
        isTrue,
      );
    });
  });

  group('ConsentService local state semantics', () {
    test('defaults to false until granted with currentNoticeVersion and respects pause flag', () async {
      const uid = 'rx-consent-1';
      expect(ConsentService.hasActiveTrackingConsent(uid), isFalse);
      expect(ConsentService.isSharingPaused(uid), isFalse);

      await CacheService.instance.set(
        CacheService.userKey(uid, 'tracking_consent'),
        {
          'granted': true,
          'purpose': 'location_and_care_sharing',
          'notice_version': ConsentService.currentNoticeVersion,
        },
      );
      expect(ConsentService.hasActiveTrackingConsent(uid), isTrue);

      await CacheService.instance.set(
        CacheService.userKey(uid, 'sharing_paused'),
        {'paused': true},
      );
      expect(ConsentService.isSharingPaused(uid), isTrue);
    });
  });
}
