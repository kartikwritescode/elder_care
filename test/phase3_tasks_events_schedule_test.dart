import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/models/timeline_item.dart';
import 'package:elder_care/core/repositories/event_repository.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/repositories/user_repository.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/modules/care_receiver/controllers/schedule_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeTaskRepository extends TaskRepository {
  TaskModel? lastUpdatedModel;
  int? lastUpdatedId;
  bool shouldSucceed = true;

  _FakeTaskRepository({super.cache});

  @override
  Future<TaskModel?> updateTask(int taskId, TaskModel model) async {
    lastUpdatedId = taskId;
    lastUpdatedModel = model;
    if (!shouldSucceed) return null;
    return model;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  group('ScheduleController.buildTimelineForDay', () {
    test('projects repeating tasks onto selectedDate and sorts correctly with events', () {
      final selectedDay = DateTime(2026, 5, 15);

      // Daily task created 5 days earlier at 10:00 AM local time.
      final taskStartLocal = DateTime(2026, 5, 10, 10, 0);
      final repeatingTask = TaskModel(
        id: 1,
        receiverId: 'rec_1',
        title: 'Morning Pill',
        datetime: taskStartLocal.toUtc().toIso8601String(),
        repeatType: 'daily',
        alarmEnabled: true,
        completedDates: const ['2026-05-14'],
      );

      // Event on selectedDay at 09:00 AM (should sort BEFORE 10:00 AM projected task).
      final morningEvent = EventModel(
        id: 2,
        title: 'Doctor Call',
        eventTime: DateTime(2026, 5, 15, 9, 0),
        category: 'Appointment',
        notes: '',
        receiverId: 'rec_1',
      );

      // Event on selectedDay at 11:00 AM (should sort AFTER 10:00 AM projected task).
      final lateEvent = EventModel(
        id: 3,
        title: 'Lunch Visit',
        eventTime: DateTime(2026, 5, 15, 11, 0),
        category: 'Activity',
        notes: '',
        receiverId: 'rec_1',
      );

      final items = ScheduleController.buildTimelineForDay(
        day: selectedDay,
        tasks: [repeatingTask],
        events: [lateEvent, morningEvent],
      );

      expect(items.length, 3);
      expect(items[0].title, 'Doctor Call');
      expect(items[1].title, 'Morning Pill');
      expect(items[2].title, 'Lunch Visit');

      // Repeating task timestamp is projected onto 2026-05-15 at 10:00.
      expect(items[1].time.year, 2026);
      expect(items[1].time.month, 5);
      expect(items[1].time.day, 15);
      expect(items[1].time.hour, 10);
      expect(items[1].time.minute, 0);
      // Completed on May 14, NOT May 15.
      expect(items[1].isCompleted, false);
    });

    test('enforces exact [startOfDay, endOfDay) event boundary without midnight leakage', () {
      final selectedDay = DateTime(2026, 5, 15);

      final prevDayEnd = EventModel(
        id: 1,
        title: 'Prev Day 23:59:59.999',
        eventTime: DateTime(2026, 5, 14, 23, 59, 59, 999),
        category: 'General',
        notes: '',
        receiverId: 'rec_1',
      );
      final exactStart = EventModel(
        id: 2,
        title: 'Exact Start 00:00:00',
        eventTime: DateTime(2026, 5, 15, 0, 0, 0, 0),
        category: 'General',
        notes: '',
        receiverId: 'rec_1',
      );
      final exactEnd = EventModel(
        id: 3,
        title: 'Next Day Start 00:00:00',
        eventTime: DateTime(2026, 5, 16, 0, 0, 0, 0),
        category: 'General',
        notes: '',
        receiverId: 'rec_1',
      );

      final items = ScheduleController.buildTimelineForDay(
        day: selectedDay,
        tasks: const [],
        events: [prevDayEnd, exactStart, exactEnd],
      );

      expect(items.length, 1);
      expect(items.first.id, 2);
      expect(items.first.title, 'Exact Start 00:00:00');
    });

    test('keeps completed one-time task visible for today with isCompleted=true', () {
      final selectedDay = DateTime(2026, 5, 15);
      final completedTask = TaskModel(
        id: 10,
        receiverId: 'rec_1',
        title: 'Blood Pressure Check',
        datetime: DateTime(2026, 5, 15, 8, 30).toUtc().toIso8601String(),
        repeatType: 'none',
        isCompleted: true,
      );

      final items = ScheduleController.buildTimelineForDay(
        day: selectedDay,
        tasks: [completedTask],
        events: const [],
      );

      expect(items.length, 1);
      expect(items.first.type, TimelineType.task);
      expect(items.first.isCompleted, true);
    });
  });

  group('TaskController repeating task completion', () {
    test('appends date key to completed_dates without setting is_completed for repeating tasks', () async {
      final fakeRepo = _FakeTaskRepository(cache: CacheService.instance);
      final controller = TaskController(taskRepository: fakeRepo);
      controller.currentReceiverId = 'rec_1';

      final repeating = TaskModel(
        id: 7,
        receiverId: 'rec_1',
        title: 'Evening Meds',
        datetime: DateTime(2026, 5, 1, 20, 0).toUtc().toIso8601String(),
        repeatType: 'daily',
        isCompleted: false,
        completedDates: const ['2026-05-14'],
      );
      controller.tasks.add(repeating);

      final ok = await controller.markTaskCompleted(
        repeating,
        0,
        completionDate: DateTime(2026, 5, 15),
        showFeedback: false,
      );

      expect(ok, true);
      expect(fakeRepo.lastUpdatedId, 7);
      expect(fakeRepo.lastUpdatedModel?.isCompleted, false);
      expect(
        fakeRepo.lastUpdatedModel?.completedDates,
        ['2026-05-14', '2026-05-15'],
      );
      // Repeating task remains in the list with updated completedDates.
      expect(controller.tasks.length, 1);
      expect(controller.tasks.first.completedDates, ['2026-05-14', '2026-05-15']);
    });

    test('sets is_completed=true and removes one-time task on DB success', () async {
      final fakeRepo = _FakeTaskRepository(cache: CacheService.instance);
      final controller = TaskController(taskRepository: fakeRepo);
      controller.currentReceiverId = 'rec_1';

      final oneTime = TaskModel(
        id: 8,
        receiverId: 'rec_1',
        title: 'Pick up prescription',
        datetime: DateTime(2026, 5, 15, 14, 0).toUtc().toIso8601String(),
        repeatType: 'none',
        isCompleted: false,
      );
      controller.tasks.add(oneTime);

      final ok = await controller.markTaskCompleted(
        oneTime,
        0,
        completionDate: DateTime(2026, 5, 15),
        showFeedback: false,
      );

      expect(ok, true);
      expect(fakeRepo.lastUpdatedModel?.isCompleted, true);
      expect(controller.tasks, isEmpty);
    });

    test('restores one-time task when repository update fails', () async {
      final fakeRepo = _FakeTaskRepository(cache: CacheService.instance)
        ..shouldSucceed = false;
      final controller = TaskController(taskRepository: fakeRepo);
      controller.currentReceiverId = 'rec_1';

      final oneTime = TaskModel(
        id: 9,
        receiverId: 'rec_1',
        title: 'Call clinic',
        datetime: DateTime(2026, 5, 15, 15, 0).toUtc().toIso8601String(),
        repeatType: 'none',
      );
      controller.tasks.add(oneTime);

      final ok = await controller.markTaskCompleted(
        oneTime,
        0,
        completionDate: DateTime(2026, 5, 15),
        showFeedback: false,
      );

      expect(ok, false);
      expect(controller.tasks.length, 1);
      expect(controller.tasks.first.id, 9);
    });
  });

  group('EventModel UTC serialization & repository null-client guards', () {
    test('EventModel.toMap writes UTC ISO string and fromMap converts to local', () {
      final localTime = DateTime(2026, 6, 20, 14, 30);
      final model = EventModel(
        id: 42,
        title: 'Cardiology Follow-up',
        eventTime: localTime,
        category: 'Appointment',
        notes: 'Bring reports',
        receiverId: 'rec_1',
      );

      final map = model.toMap();
      final serialized = map['event_time'] as String;
      expect(serialized.endsWith('Z'), true);

      final decoded = EventModel.fromMap(map);
      expect(decoded.eventTime.isUtc, false);
      expect(
        decoded.eventTime.millisecondsSinceEpoch,
        localTime.millisecondsSinceEpoch,
      );
    });

    test('repositories return false when Supabase client is unavailable', () async {
      final taskRepo = TaskRepository(cache: CacheService.instance);
      final eventRepo = EventRepository(cache: CacheService.instance);
      final userRepo = UserRepository(cache: CacheService.instance);

      expect(await taskRepo.deleteTask(1, 'rec_1'), false);
      expect(await eventRepo.deleteEvent(1, 'rec_1'), false);
      expect(await userRepo.updateUser('usr_1', {'full_name': 'Updated'}), false);
    });
  });
}
