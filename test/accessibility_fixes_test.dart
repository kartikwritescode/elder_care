import 'package:elder_care/app/utils/user_error_messages.dart';
import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/models/timeline_item.dart';
import 'package:elder_care/modules/care_receiver/controllers/schedule_controller.dart';
import 'package:elder_care/modules/care_receiver/views/carereciever_dashboard.dart';
import 'package:elder_care/modules/care_receiver/widgets/context_strip.dart';
import 'package:elder_care/modules/care_receiver/widgets/mood_dialog.dart';
import 'package:elder_care/modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import 'package:elder_care/modules/caregiver/controllers/location_controller.dart';
import 'package:elder_care/modules/caregiver/widgets/safe_zone_bottom_panel.dart';
import 'package:elder_care/modules/caregiver/widgets/statussection.dart';
import 'package:elder_care/modules/dashboard/controllers/nav_controller.dart';
import 'package:elder_care/modules/dashboard/widgets/bottom_navigation_bar.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/events/views/eventssection.dart';
import 'package:elder_care/modules/events/widgets/event_card.dart';
import 'package:elder_care/modules/tasks/widgets/task_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    try {
      await Supabase.initialize(
        url: 'https://example.supabase.co',
        anonKey: 'test-anon-key',
      );
    } catch (_) {}
  });

  setUp(() {
    Get.testMode = true;
  });

  tearDown(() {
    Get.reset();
  });

  Future<void> pumpSmallAt200(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(360 * 2, 640 * 2);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 640),
          textScaler: TextScaler.linear(2.0),
        ),
        child: GetMaterialApp(
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('A11Y-02 / A11Y-03 / A11Y-04 — Small 5-inch @ 200% font scale', () {
    testWidgets('CareReceiverBottomNavBar does not overflow and labels all 4 tabs',
        (tester) async {
      final nav = Get.put(NavController());
      nav.selectedIndex.value = 2; // Schedule (longest label)

      await pumpSmallAt200(
        tester,
        Align(
          alignment: Alignment.bottomCenter,
          child: CareReceiverBottomNavBar(),
        ),
      );

      expect(tester.takeException(), isNull);
      for (final label in ['Home', 'Chat', 'Schedule', 'Profile']) {
        expect(find.bySemanticsLabel(label), findsOneWidget);
      }
      final semanticsSizes = tester
          .getSemantics(find.bySemanticsLabel('Chat'))
          .rect
          .size;
      expect(semanticsSizes.height, greaterThanOrEqualTo(44.0));
      expect(semanticsSizes.width, greaterThanOrEqualTo(48.0));
    });

    testWidgets('TaskTile does not overflow and keeps >=48dp complete button',
        (tester) async {
      final task = TaskModel(
        id: 1,
        receiverId: 'r1',
        title: 'Morning Blood Pressure Medicine',
        datetime: DateTime(2026, 12, 22, 9, 30).toIso8601String(),
        alarmEnabled: true,
        taskType: 'medicine',
        dosage: '1 tablet',
        repeatType: 'daily',
      );

      await pumpSmallAt200(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: TaskTile(task: task, onDone: () {}),
        ),
      );

      expect(tester.takeException(), isNull);
      final doneFinder =
          find.bySemanticsLabel('Mark Morning Blood Pressure Medicine as completed');
      expect(doneFinder, findsOneWidget);
      final doneSize = tester.getSize(doneFinder);
      expect(doneSize.width, greaterThanOrEqualTo(48.0));
      expect(doneSize.height, greaterThanOrEqualTo(48.0));
    });

    testWidgets('EventCardCompact does not overflow at 200% font scale',
        (tester) async {
      final event = EventModel(
        id: 1,
        receiverId: 'r1',
        title: 'Cardiology Follow-up Appointment',
        category: 'Medication',
        eventTime: DateTime(2026, 12, 23, 16, 0),
        notes: 'Bring prescriptions',
      );

      await pumpSmallAt200(
        tester,
        Padding(
          padding: const EdgeInsets.all(16),
          child: EventCardCompact(event: event),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Medication'), findsOneWidget);
    });

    testWidgets('EventSection Obx tracks events without nested Builder error',
        (tester) async {
      final eventsController = Get.put(EventsController());
      eventsController.events.assignAll([
        EventModel(
          id: 1,
          receiverId: 'r1',
          title: 'Evening Walk',
          category: 'Activity',
          eventTime: DateTime(2026, 12, 23, 18, 0),
          notes: '',
        ),
      ]);

      await pumpSmallAt200(
        tester,
        EventSection(),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Events'), findsOneWidget);
      expect(find.text('Evening Walk'), findsOneWidget);
    });

    testWidgets('ContextStrip does not overflow at 200% font scale',
        (tester) async {
      await pumpSmallAt200(
        tester,
        ContextStrip(
          items: [
            ContextStripItem(
              icon: Icons.event,
              title: 'Upcoming',
              subtitle: 'Morning Medicine Reminder at 9:30 AM',
              color: Colors.teal.shade700,
            ),
            ContextStripItem(
              icon: Icons.medication,
              title: "Today's Tasks",
              subtitle: '8 pending reminders scheduled',
              color: Colors.orange.shade800,
            ),
          ],
        ),
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('MoodDialogContent shows readable labels and survives 200% font',
        (tester) async {
      final selected = 'happy'.obs;
      final submitting = false.obs;

      await pumpSmallAt200(
        tester,
        MoodDialogContent(
          moodOptions: const [
            {'key': 'very_happy', 'emoji': '😄'},
            {'key': 'happy', 'emoji': '😃'},
            {'key': 'neutral', 'emoji': '😐'},
            {'key': 'sad', 'emoji': '😔'},
            {'key': 'very_sad', 'emoji': '😣'},
          ],
          selectedMood: selected,
          isSubmitting: submitting,
          showAnimation: false,
          onSubmit: (_) async {},
          onClose: () {},
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('Mood: very happy'), findsOneWidget);
      expect(find.bySemanticsLabel('Mood: happy'), findsOneWidget);
      expect(find.bySemanticsLabel('Mood: neutral'), findsOneWidget);
      expect(find.bySemanticsLabel('Mood: sad'), findsOneWidget);
      expect(find.bySemanticsLabel('Mood: very sad'), findsOneWidget);
    });
  });

  group('A11Y-08 — UserErrorMessages plain-language sanitizer', () {
    test('maps timeout, network, rate limit, expiry, and unknown errors safely', () {
      expect(
        UserErrorMessages.friendlyError(
          Exception('TimeoutException after 0:00:10'),
          fallback: 'Fallback.',
        ),
        contains('took too long'),
      );
      expect(
        UserErrorMessages.friendlyError(
          Exception('SocketException: Failed host lookup'),
          fallback: 'Fallback.',
        ),
        contains('No internet connection'),
      );
      expect(
        UserErrorMessages.friendlyError(
          Exception('PostgrestException(code: 429 rate limit exceeded)'),
          fallback: 'Fallback.',
        ),
        contains('Too many tries'),
      );
      final unknown = UserErrorMessages.friendlyError(
        Exception('PostgrestException(message: internal sql syntax 42601)'),
        fallback: 'Could not save. Please try again.',
      );
      expect(unknown, 'Could not save. Please try again.');
      expect(unknown.contains('42601'), isFalse);
    });
  });

  group('BUG-12 — Home vs Schedule today task count parity', () {
    test('counts only tasks scheduled for today and not completed today', () {
      final today = DateTime(2026, 12, 23, 10, 0);
      const todayKey = '2026-12-23';

      final tasks = [
        // Past one-shot uncompleted task -> MUST NOT be counted for today
        TaskModel(
          id: 1,
          receiverId: 'r1',
          title: 'Yesterday Pill',
          datetime: DateTime(2026, 12, 22, 9, 0).toIso8601String(),
          repeatType: 'none',
          isCompleted: false,
        ),
        // Tomorrow one-shot -> MUST NOT be counted for today
        TaskModel(
          id: 2,
          receiverId: 'r1',
          title: 'Tomorrow Walk',
          datetime: DateTime(2026, 12, 24, 9, 0).toIso8601String(),
          repeatType: 'none',
          isCompleted: false,
        ),
        // Task without datetime -> MUST NOT be counted (matches Schedule)
        const TaskModel(
          id: 3,
          receiverId: 'r1',
          title: 'Unscheduled Note',
          repeatType: 'none',
          isCompleted: false,
        ),
        // Today one-shot pending -> COUNTED
        TaskModel(
          id: 4,
          receiverId: 'r1',
          title: 'Lunch Vitamin',
          datetime: DateTime(2026, 12, 23, 13, 0).toIso8601String(),
          repeatType: 'none',
          isCompleted: false,
        ),
        // Daily repeating started earlier, pending today -> COUNTED
        TaskModel(
          id: 5,
          receiverId: 'r1',
          title: 'Daily BP Med',
          datetime: DateTime(2026, 12, 20, 8, 0).toIso8601String(),
          repeatType: 'daily',
          completedDates: const ['2026-12-22'],
        ),
        // Daily repeating already completed today -> NOT COUNTED
        TaskModel(
          id: 6,
          receiverId: 'r1',
          title: 'Morning Water',
          datetime: DateTime(2026, 12, 20, 7, 0).toIso8601String(),
          repeatType: 'daily',
          completedDates: const [todayKey],
        ),
      ];

      final homePendingCount =
          ReceiverDashboardScreen.countPendingTasksForDay(tasks, today);
      final scheduleTasks = ScheduleController.buildTimelineForDay(
        day: today,
        tasks: tasks,
        events: const [],
      ).where((e) => e.type == TimelineType.task).toList();
      final schedulePendingCount =
          scheduleTasks.where((e) => !e.isCompleted).length;

      expect(homePendingCount, 2);
      expect(homePendingCount, schedulePendingCount);
    });
  });

  group('BUG-17 & BUG-19 — Status phrasing, mood labels, watch & safe zone semantics', () {
    test('formats location freshness strings cleanly', () {
      final now = DateTime(2026, 12, 23, 12, 0);
      expect(
        CaregiverDashboardController.formatLocationStatus(null, now),
        'Location unavailable',
      );
      expect(
        CaregiverDashboardController.formatLocationStatus(
          now.subtract(const Duration(seconds: 20)),
          now,
        ),
        'Last updated just now',
      );
      expect(
        CaregiverDashboardController.formatLocationStatus(
          now.subtract(const Duration(minutes: 1)),
          now,
        ),
        'Last updated 1m ago',
      );
      expect(
        CaregiverDashboardController.formatLocationStatus(
          now.subtract(const Duration(hours: 2)),
          now,
        ),
        'Location outdated • 2h ago',
      );
    });

    test('mood labels stay concise to prevent truncation', () {
      expect(StatusSection.moodLabel('', false), 'No mood yet');
      expect(StatusSection.moodLabel('very_happy', true), 'Great');
      expect(StatusSection.moodLabel('happy', true), 'Good');
      expect(StatusSection.moodLabel('neutral', true), 'Okay');
      expect(StatusSection.moodLabel('sad', true), 'Low');
      expect(StatusSection.moodLabel('very_sad', true), 'Very low');
      expect(StatusSection.moodLabel('unknown', true), 'No mood');
    });

    testWidgets('StatusSection exposes watch semantics and avoids overflow',
        (tester) async {
      tester.view.physicalSize = const Size(360 * 2, 640 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final cgCtrl = Get.put(CaregiverDashboardController());
      cgCtrl.moodAvailable.value = false;
      cgCtrl.fitbitConnected.value = false;
      cgCtrl.battery.value = 100;
      cgCtrl.isBatteryStale.value = true;
      cgCtrl.batteryAgeText.value = '2h';
      cgCtrl.lastLocationUpdate.value = DateTime.now();

      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(body: Center(child: StatusSection())),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('No mood yet'), findsOneWidget);
      expect(find.bySemanticsLabel('Watch disconnected'), findsOneWidget);
      expect(find.byTooltip('Watch disconnected'), findsOneWidget);

      handle.dispose();
      cgCtrl.onClose();
    });

    testWidgets('StatusSection exposes Watch connected semantics when paired',
        (tester) async {
      tester.view.physicalSize = const Size(360 * 2, 640 * 2);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final cgCtrl = Get.put(CaregiverDashboardController());
      cgCtrl.moodAvailable.value = true;
      cgCtrl.receiverMood.value = 'very_happy';
      cgCtrl.fitbitConnected.value = true;
      cgCtrl.battery.value = 90;
      cgCtrl.lastLocationUpdate.value = DateTime.now();

      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        const GetMaterialApp(
          home: Scaffold(body: Center(child: StatusSection())),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Great'), findsOneWidget);
      expect(find.bySemanticsLabel('Watch connected'), findsOneWidget);
      expect(find.byTooltip('Watch connected'), findsOneWidget);

      handle.dispose();
      cgCtrl.onClose();
    });

    testWidgets('Remove Safe Zone exposes button semantics', (tester) async {
      final locCtrl = LocationController(linkedUserId: 'r1');
      locCtrl.safeZoneStatus.value = SafeZoneStatus.inside;
      locCtrl.safeCenter.value = const LatLng(28.6139, 77.2090);
      locCtrl.safeRadius.value = 300;
      locCtrl.distanceFromCenterMeters.value = 40;
      locCtrl.timeAgo.value = '1m ago';
      locCtrl.locationFreshness.value = LocationFreshness.fresh;

      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Center(
              child: SafeZoneBottomPanel(
                controller: locCtrl,
                onUseReceiverLocation: () {},
                onRemoveSafeZone: () {},
                onDirections: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final node = tester.getSemantics(find.bySemanticsLabel('Remove Safe Zone'));
      expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
      handle.dispose();
    });
  });
}
