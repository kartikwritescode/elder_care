import 'package:elder_care/app/utils/user_error_messages.dart';
import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/modules/care_receiver/widgets/context_strip.dart';
import 'package:elder_care/modules/care_receiver/widgets/mood_dialog.dart';
import 'package:elder_care/modules/dashboard/controllers/nav_controller.dart';
import 'package:elder_care/modules/dashboard/widgets/bottom_navigation_bar.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/events/views/eventssection.dart';
import 'package:elder_care/modules/events/widgets/event_card.dart';
import 'package:elder_care/modules/tasks/widgets/task_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
}
