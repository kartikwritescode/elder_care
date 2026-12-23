import 'package:elder_care/core/config/app_config.dart';
import 'package:elder_care/core/services/app_logger.dart';
import 'package:elder_care/core/services/app_update_service.dart';
import 'package:elder_care/core/services/consent_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppLogger PII scrubbing (REL-12)', () {
    test('redacts emails, JWTs, phone numbers, and coordinate pairs', () {
      const raw =
          'User alice@example.com phone +91 9876543210 at 12.9716, 77.5946 '
          'token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.signature123';
      final scrubbed = AppLogger.scrub(raw);
      expect(scrubbed.contains('alice@example.com'), isFalse);
      expect(scrubbed.contains('9876543210'), isFalse);
      expect(scrubbed.contains('12.9716'), isFalse);
      expect(scrubbed.contains('77.5946'), isFalse);
      expect(scrubbed.contains('eyJhbGci'), isFalse);
      expect(scrubbed, contains('[REDACTED_EMAIL]'));
      expect(scrubbed, contains('[REDACTED_JWT]'));
      expect(scrubbed, contains('[REDACTED_COORDS]'));
      expect(scrubbed, contains('[REDACTED_PHONE]'));
    });
  });

  group('AppUpdateService.evaluateConfig (REL-16)', () {
    test('returns maintenance when maintenance_mode is true', () {
      final decision = AppUpdateService.evaluateConfig(
        currentBuild: 5,
        row: {
          'maintenance_mode': true,
          'maintenance_message': 'Scheduled upgrade',
          'min_supported_build': 1,
          'latest_build': 10,
        },
      );
      expect(decision.requirement, AppUpdateRequirement.maintenance);
      expect(decision.message, 'Scheduled upgrade');
    });

    test('returns required when currentBuild < min_supported_build', () {
      final decision = AppUpdateService.evaluateConfig(
        currentBuild: 2,
        row: {
          'maintenance_mode': false,
          'min_supported_build': 3,
          'latest_build': 5,
        },
      );
      expect(decision.requirement, AppUpdateRequirement.required);
    });

    test('returns recommended when currentBuild < latest_build', () {
      final decision = AppUpdateService.evaluateConfig(
        currentBuild: 3,
        row: {
          'maintenance_mode': false,
          'min_supported_build': 3,
          'latest_build': 5,
        },
      );
      expect(decision.requirement, AppUpdateRequirement.recommended);
    });

    test('returns none when up to date', () {
      final decision = AppUpdateService.evaluateConfig(
        currentBuild: 5,
        row: {
          'maintenance_mode': false,
          'min_supported_build': 3,
          'latest_build': 5,
        },
      );
      expect(decision.requirement, AppUpdateRequirement.none);
    });
  });

  group('AppConfig & ConsentService defaults (REL-09, REL-16)', () {
    test('uses unified support email and emergency number 112', () {
      expect(AppConfig.supportEmail, 'work.kartikkumar@gmail.com');
      expect(AppConfig.emergencyNumber, '112');
      expect(ConsentService.currentNoticeVersion, isNotEmpty);
    });
  });
}
