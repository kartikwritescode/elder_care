import 'package:elder_care/core/models/event_model.dart';
import 'package:elder_care/core/models/task_model.dart';
import 'package:elder_care/core/repositories/task_repository.dart';
import 'package:elder_care/core/services/cache_service.dart';
import 'package:elder_care/modules/care_receiver/controllers/schedule_controller.dart';
import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:elder_care/modules/tasks/controllers/task_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DelayedFakeTaskRepository extends TaskRepository {
  final List<TaskModel> result;
  final Duration delay;

  _DelayedFakeTaskRepository({
    required this.result,
    required this.delay,
  }) : super(supabase: null, cache: CacheService.instance);

  @override
  Future<List<TaskModel>> getTasks(
    String receiverId, {
    bool forceRemote = false,
    Duration maxAge = const Duration(minutes: 5),
    int pageSize = 200,
    int page = 0,
    void Function(List<TaskModel> cached)? onCacheLoaded,
  }) async {
    await Future<void>.delayed(delay);
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await CacheService.instance.init();
  });

  tearDown(() {
    Get.reset();
  });

  group('Phase 02 TaskModel cache serialization', () {
    test('toCacheMap preserves sync metadata while toMap omits server columns', () {
      const task = TaskModel(
        id: 42,
        receiverId: 'rx-1',
        title: 'Metformin',
        datetime: '2026-12-25T08:00:00.000Z',
        alarmEnabled: true,
        scheduleVersion: 7,
        updatedAt: '2026-12-25T07:55:00.000Z',
        deletedAt: null,
      );

      final dbMap = task.toMap();
      expect(dbMap.containsKey('schedule_version'), isFalse);
      expect(dbMap.containsKey('updated_at'), isFalse);
      expect(dbMap.containsKey('deleted_at'), isFalse);

      final cacheMap = task.toCacheMap();
      expect(cacheMap['schedule_version'], 7);
      expect(cacheMap['updated_at'], '2026-12-25T07:55:00.000Z');
      expect(cacheMap.containsKey('deleted_at'), isFalse);

      final roundTripped = TaskModel.fromMap(cacheMap);
      expect(roundTripped.scheduleVersion, 7);
      expect(roundTripped.updatedAt, '2026-12-25T07:55:00.000Z');
      expect(roundTripped.deletedAt, isNull);
    });
  });

  group('Phase 02 ScheduleController malformed datetime resilience', () {
    test('shouldAppearOnDay and buildTimelineForDay ignore malformed timestamps', () {
      final targetDay = DateTime(2026, 12, 25);
      const badTask = TaskModel(
        id: 1,
        receiverId: 'rx-1',
        title: 'Bad Date Task',
        datetime: 'not-a-valid-iso-date',
        repeatType: 'daily',
      );
      const emptyTask = TaskModel(
        id: 2,
        receiverId: 'rx-1',
        title: 'Empty Date Task',
        datetime: '',
        repeatType: 'none',
      );
      const goodTask = TaskModel(
        id: 3,
        receiverId: 'rx-1',
        title: 'Morning Pill',
        datetime: '2026-12-25T09:00:00.000Z',
        repeatType: 'daily',
      );

      expect(ScheduleController.shouldAppearOnDay(badTask, targetDay), isFalse);
      expect(ScheduleController.shouldAppearOnDay(emptyTask, targetDay), isFalse);
      expect(ScheduleController.shouldAppearOnDay(goodTask, targetDay), isTrue);

      final timeline = ScheduleController.buildTimelineForDay(
        day: targetDay,
        tasks: const [badTask, emptyTask, goodTask],
        events: const <EventModel>[],
      );
      expect(timeline.length, 1);
      expect(timeline.first.title, 'Morning Pill');
    });
  });

  group('Phase 02 Logout race invalidation', () {
    test('TaskController.resetState invalidates in-flight loadTasksForReceiver', () async {
      final fakeRepo = _DelayedFakeTaskRepository(
        result: const [
          TaskModel(
            id: 99,
            receiverId: 'rx-stale',
            title: 'Stale User Task',
          ),
        ],
        delay: const Duration(milliseconds: 50),
      );
      final ctrl = TaskController(taskRepository: fakeRepo);

      final futureLoad = ctrl.loadTasksForReceiver('rx-stale');
      ctrl.resetState();
      await futureLoad;

      expect(ctrl.tasks, isEmpty);
      expect(ctrl.currentReceiverId, isNull);
    });

    test('EventsController.resetState clears state safely', () {
      final ctrl = EventsController();
      ctrl.currentReceiverId = 'rx-stale';
      ctrl.events.add(
        EventModel(
          id: 7,
          title: 'Stale Event',
          eventTime: DateTime(2026, 12, 25, 10, 0),
          category: 'General',
          notes: '',
          receiverId: 'rx-stale',
        ),
      );
      ctrl.resetState();
      expect(ctrl.events, isEmpty);
      expect(ctrl.currentReceiverId, isNull);
      ctrl.onClose();
    });
  });
}
