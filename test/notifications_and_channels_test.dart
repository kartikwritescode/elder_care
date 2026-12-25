import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/services/alarm_sync_service.dart';
import 'package:elder_care/core/services/native_alarm_service.dart';
import 'package:elder_care/core/services/notification_service.dart';
import 'package:elder_care/modules/care_receiver/views/receiver_notifications_screen.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    Get.testMode = true;
    AlarmSyncService.latestReadiness.value = null;
  });

  tearDown(() {
    AlarmSyncService.latestReadiness.value = null;
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('eldercare/alarm'),
      null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('dexterous.com/flutter/local_notifications'),
      null,
    );
    Get.reset();
  });

  group('BUG-08 — NotificationService Android channel ownership', () {
    test('delegates channel creation to native Kotlin without calling flutter_local_notifications', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      final nativeCalls = <String>[];
      final localNotifCalls = <String>[];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('eldercare/alarm'),
        (MethodCall call) async {
          nativeCalls.add(call.method);
          if (call.method == 'ensureNotificationChannels') return true;
          return null;
        },
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (MethodCall call) async {
          localNotifCalls.add(call.method);
          return null;
        },
      );

      final ok = await NotificationService.ensureAndroidChannels();
      expect(ok, isTrue);
      expect(nativeCalls, ['ensureNotificationChannels']);
      expect(
        localNotifCalls,
        isNot(contains('createNotificationChannel')),
      );
      expect(localNotifCalls, isEmpty);
    });

    test('skips native channel call on non-Android platforms', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      var called = false;
      final ok = await NotificationService.ensureAndroidChannels(
        nativeEnsurer: () async {
          called = true;
          return true;
        },
      );
      expect(ok, isFalse);
      expect(called, isFalse);
    });

    test('uses versioned v2 alarm channel IDs so in-place upgrades get bypassDnd and alarm sound', () {
      expect(NotificationService.alarmChannelId, 'alarm_channel_v2');
      expect(NotificationService.alarmSilentChannelId, 'alarm_silent_channel_v2');
      expect(NotificationService.missedAlarmChannelId, 'missed_alarm_channel_v2');
    });
  });

  group('BUG-14 — ReceiverNotificationsScreen helpers', () {
    test('partitions today overdue vs upcoming reminders and excludes completed/deleted', () {
      final now = DateTime(2026, 12, 23, 14, 0); // Wednesday

      final overdueMed = TaskModel(
        id: 1,
        receiverId: 'rx-1',
        title: 'Morning BP Pill',
        datetime: DateTime(2026, 12, 20, 9, 0).toUtc().toIso8601String(),
        repeatType: 'daily',
        localTime: '09:00:00',
        taskType: 'medicine',
        dosage: '10mg',
      );
      final upcomingMed = TaskModel(
        id: 2,
        receiverId: 'rx-1',
        title: 'Evening Vitamin',
        datetime: DateTime(2026, 12, 20, 20, 30).toUtc().toIso8601String(),
        repeatType: 'daily',
        localTime: '20:30:00',
        taskType: 'medicine',
      );
      final completedToday = TaskModel(
        id: 3,
        receiverId: 'rx-1',
        title: 'Already Taken',
        datetime: DateTime(2026, 12, 20, 8, 0).toUtc().toIso8601String(),
        repeatType: 'daily',
        localTime: '08:00:00',
        completedDates: const ['2026-12-23'],
      );
      final deletedTask = TaskModel(
        id: 4,
        receiverId: 'rx-1',
        title: 'Deleted Med',
        datetime: DateTime(2026, 12, 20, 10, 0).toUtc().toIso8601String(),
        repeatType: 'daily',
        deletedAt: '2026-12-22T00:00:00Z',
      );
      final wedCustom = TaskModel(
        id: 5,
        receiverId: 'rx-1',
        title: 'Wednesday Walk',
        datetime: DateTime(2026, 12, 16, 17, 0).toUtc().toIso8601String(),
        repeatType: 'custom',
        repeatDays: const ['wed', 'fri'],
        localTime: '17:00:00',
      );
      final otherDayCustom = TaskModel(
        id: 6,
        receiverId: 'rx-1',
        title: 'Monday Physio',
        datetime: DateTime(2026, 12, 14, 17, 0).toUtc().toIso8601String(),
        repeatType: 'custom',
        repeatDays: const ['mon'],
        localTime: '17:00:00',
      );

      final result = ReceiverNotificationsScreen.partitionTodayReminders(
        [overdueMed, upcomingMed, completedToday, deletedTask, wedCustom, otherDayCustom],
        now,
      );

      expect(result.overdue.map((e) => e.task.title).toList(), ['Morning BP Pill']);
      expect(
        result.upcoming.map((e) => e.task.title).toList(),
        ['Wednesday Walk', 'Evening Vitamin'],
      );
    });

    test('filters out past-day events and sorts upcoming ascending', () {
      final now = DateTime(2026, 12, 23, 14, 0);
      final events = [
        EventModel(
          id: 1,
          receiverId: 'rx-1',
          title: 'Yesterday Call',
          eventTime: DateTime(2026, 12, 22, 18, 0),
          category: 'Reminder',
          notes: '',
        ),
        EventModel(
          id: 2,
          receiverId: 'rx-1',
          title: 'Dentist',
          eventTime: DateTime(2026, 12, 25, 11, 0),
          category: 'Appointment',
          notes: 'Bring card',
        ),
        EventModel(
          id: 3,
          receiverId: 'rx-1',
          title: 'Doctor Follow-up',
          eventTime: DateTime(2026, 12, 23, 16, 30),
          category: 'Appointment',
          notes: '',
        ),
      ];

      final upcoming = ReceiverNotificationsScreen.filterUpcomingEvents(events, now);
      expect(upcoming.map((e) => e.title).toList(), ['Doctor Follow-up', 'Dentist']);
    });
  });

  group('BUG-14 — ReceiverNotificationsScreen widget', () {
    testWidgets('renders clean empty state when no alerts, reminders, or updates exist', (tester) async {
      Get.put(TaskController());
      Get.put(EventsController());

      await tester.pumpWidget(
        MaterialApp(
          home: ReceiverNotificationsScreen(
            nowOverride: DateTime(2026, 12, 23, 14, 0),
            doseUpdatesLoader: () async => const [],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Notifications'), findsOneWidget);
      expect(find.text("You're all caught up"), findsOneWidget);
      expect(find.text('No reminders, alerts, or recent updates right now.'), findsOneWidget);
      expect(find.text('Overdue Today'), findsNothing);
      expect(find.text('Upcoming Today'), findsNothing);
      expect(find.text('Attention Needed'), findsNothing);
    });

    testWidgets('renders populated overdue, upcoming reminders, events, and dose updates', (tester) async {
      final now = DateTime(2026, 12, 23, 14, 0);
      final taskController = Get.put(TaskController());
      final eventsController = Get.put(EventsController());

      taskController.tasks.assignAll([
        TaskModel(
          id: 10,
          receiverId: 'rx-1',
          title: 'Metformin',
          datetime: DateTime(2026, 12, 23, 8, 30).toUtc().toIso8601String(),
          repeatType: 'daily',
          localTime: '08:30:00',
          taskType: 'medicine',
          dosage: '500mg',
          instructions: 'After breakfast',
        ),
        TaskModel(
          id: 11,
          receiverId: 'rx-1',
          title: 'Evening Walk',
          datetime: DateTime(2026, 12, 23, 18, 0).toUtc().toIso8601String(),
          repeatType: 'daily',
          localTime: '18:00:00',
        ),
      ]);

      eventsController.events.assignAll([
        EventModel(
          id: 20,
          receiverId: 'rx-1',
          title: 'Cardiology Checkup',
          eventTime: DateTime(2026, 12, 24, 10, 0),
          category: 'Appointment',
          notes: 'City Clinic',
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: ReceiverNotificationsScreen(
            nowOverride: now,
            doseUpdatesLoader: () async => [
              CareDoseUpdate(
                id: 'dl-1',
                title: 'Vitamin D',
                dosage: '1000 IU',
                status: 'taken',
                timestamp: DateTime(2026, 12, 23, 13, 45),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("You're all caught up"), findsNothing);
      expect(find.text('Overdue Today'), findsOneWidget);
      expect(find.text('Metformin'), findsOneWidget);
      expect(find.text('500mg · After breakfast'), findsOneWidget);
      expect(find.text('Upcoming Today'), findsOneWidget);
      expect(find.text('Evening Walk'), findsOneWidget);
      expect(find.text('Upcoming Events'), findsOneWidget);
      expect(find.text('Cardiology Checkup'), findsOneWidget);
      expect(find.text('Recent Care Updates'), findsOneWidget);
      expect(find.text('Vitamin D · 1000 IU'), findsOneWidget);
      expect(find.text('Taken'), findsOneWidget);
    });

    testWidgets('renders alarm readiness warning item with action buttons', (tester) async {
      Get.put(TaskController());
      Get.put(EventsController());

      AlarmSyncService.latestReadiness.value = const AlarmReadiness(
        exactAlarmGranted: false,
        fullScreenGranted: true,
        notificationsGranted: true,
        batteryOptExempt: false,
        alarmStreamVolume: 0,
        alarmStreamMaxVolume: 15,
        dndBypassGranted: false,
        zenMode: 1,
        persistedAlarmCount: 2,
        pendingDoseEventCount: 0,
        manufacturer: 'TestOEM',
        model: 'ModelX',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ReceiverNotificationsScreen(
            nowOverride: DateTime(2026, 12, 23, 14, 0),
            doseUpdatesLoader: () async => const [],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Attention Needed'), findsOneWidget);
      expect(find.text('Alarms may not ring reliably'), findsOneWidget);
      expect(find.text('• Exact alarms not allowed'), findsOneWidget);
      expect(find.text('• Battery optimization active'), findsOneWidget);
      expect(find.text('• Alarm volume is muted (0)'), findsOneWidget);
      expect(find.text('Unmute Alarm'), findsOneWidget);
      expect(find.text('Allow Exact'), findsOneWidget);
      expect(find.text('Battery Settings'), findsOneWidget);
    });

    testWidgets('back button pops the notifications route cleanly', (tester) async {
      Get.put(TaskController());
      Get.put(EventsController());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReceiverNotificationsScreen(
                        nowOverride: DateTime(2026, 12, 23, 14, 0),
                        doseUpdatesLoader: () async => const [],
                      ),
                    ),
                  );
                },
                child: const Text('Open Bell'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Bell'));
      await tester.pumpAndSettle();
      expect(find.text('Notifications'), findsOneWidget);

      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('Open Bell'), findsOneWidget);
      expect(find.text('Notifications'), findsNothing);
    });
  });
}
