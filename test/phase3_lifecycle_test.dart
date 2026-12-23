import 'package:elder_care/core/services/notification_service.dart';
import 'package:elder_care/modules/care_receiver/controllers/activity_controller.dart';
import 'package:elder_care/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ActivityController lifecycle tests', () {
    test('pauseWatcher, resumeWatcher, and resetState manage timer cleanly', () async {
      final controller = ActivityController();
      expect(controller.isWatcherRunning, false);

      controller.resumeWatcher();
      expect(controller.isWatcherRunning, true);

      // Calling resumeWatcher again does not crash or fail.
      controller.resumeWatcher();
      expect(controller.isWatcherRunning, true);

      await controller.markActive(syncToServer: false);
      expect(controller.isOnline.value, true);

      controller.pauseWatcher();
      expect(controller.isWatcherRunning, false);

      controller.resetState();
      expect(controller.isOnline.value, false);
      expect(controller.lastSeenText.value, '');
      expect(controller.lastActivityAt, isNull);
      expect(controller.lastSyncedAt, isNull);

      controller.onClose();
      expect(controller.isWatcherRunning, false);
    });
  });

  group('Health Connect step sync dedup tests', () {
    test('skips unchanged step counts and negative values, writes on change or new day', () {
      expect(
        ReceiverDashboardController.shouldSyncSteps(
          steps: 1200,
          dateKey: '2026-12-20',
          lastSyncedSteps: null,
          lastSyncedDate: null,
        ),
        true,
      );

      expect(
        ReceiverDashboardController.shouldSyncSteps(
          steps: 1200,
          dateKey: '2026-12-20',
          lastSyncedSteps: 1200,
          lastSyncedDate: '2026-12-20',
        ),
        false,
      );

      expect(
        ReceiverDashboardController.shouldSyncSteps(
          steps: 1450,
          dateKey: '2026-12-20',
          lastSyncedSteps: 1200,
          lastSyncedDate: '2026-12-20',
        ),
        true,
      );

      // New day rollover always writes even if step count matches yesterday's.
      expect(
        ReceiverDashboardController.shouldSyncSteps(
          steps: 1200,
          dateKey: '2026-12-21',
          lastSyncedSteps: 1200,
          lastSyncedDate: '2026-12-20',
        ),
        true,
      );

      expect(
        ReceiverDashboardController.shouldSyncSteps(
          steps: -1,
          dateKey: '2026-12-21',
          lastSyncedSteps: null,
          lastSyncedDate: null,
        ),
        false,
      );
    });
  });

  group('NotificationService FCM token dedup tests', () {
    test('skips null, empty, and unchanged tokens and writes rotated tokens', () {
      expect(
        NotificationService.shouldUpdateFcmToken(
          incomingToken: null,
          cachedToken: 'abc',
        ),
        false,
      );
      expect(
        NotificationService.shouldUpdateFcmToken(
          incomingToken: '',
          cachedToken: 'abc',
        ),
        false,
      );
      expect(
        NotificationService.shouldUpdateFcmToken(
          incomingToken: 'abc',
          cachedToken: 'abc',
        ),
        false,
      );
      expect(
        NotificationService.shouldUpdateFcmToken(
          incomingToken: 'xyz',
          cachedToken: 'abc',
        ),
        true,
      );
      expect(
        NotificationService.shouldUpdateFcmToken(
          incomingToken: 'abc',
          cachedToken: null,
        ),
        true,
      );
    });

    test('shouldPersistTokenForSession heals token once per session and skips duplicate same-session writes', () {
      // First sync of session writes even when disk cache already matches.
      expect(
        NotificationService.shouldPersistTokenForSession(
          userId: 'u1',
          incomingToken: 'tok1',
          cachedToken: 'tok1',
          sessionSyncedUserId: null,
          sessionSyncedToken: null,
        ),
        true,
      );
      // Same session + same token + same cache skips redundant DB write.
      expect(
        NotificationService.shouldPersistTokenForSession(
          userId: 'u1',
          incomingToken: 'tok1',
          cachedToken: 'tok1',
          sessionSyncedUserId: 'u1',
          sessionSyncedToken: 'tok1',
        ),
        false,
      );
      // Force always writes (e.g. after permission newly granted or token refresh).
      expect(
        NotificationService.shouldPersistTokenForSession(
          userId: 'u1',
          incomingToken: 'tok1',
          cachedToken: 'tok1',
          sessionSyncedUserId: 'u1',
          sessionSyncedToken: 'tok1',
          force: true,
        ),
        true,
      );
      // Different user on same device writes.
      expect(
        NotificationService.shouldPersistTokenForSession(
          userId: 'u2',
          incomingToken: 'tok1',
          cachedToken: 'tok1',
          sessionSyncedUserId: 'u1',
          sessionSyncedToken: 'tok1',
        ),
        true,
      );
      // Rotated token writes.
      expect(
        NotificationService.shouldPersistTokenForSession(
          userId: 'u1',
          incomingToken: 'tok2',
          cachedToken: 'tok1',
          sessionSyncedUserId: 'u1',
          sessionSyncedToken: 'tok1',
        ),
        true,
      );
    });
  });
}
