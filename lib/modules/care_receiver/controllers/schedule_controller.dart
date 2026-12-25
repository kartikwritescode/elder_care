import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../../core/models/event_model.dart';
import '../../../../core/models/task_model.dart';
import '../../../../core/models/timeline_item.dart';
import '../../../../core/repositories/event_repository.dart';
import '../../../../core/repositories/task_repository.dart';
import '../../../../core/services/fcm_service.dart';
import '../../../../core/services/native_alarm_service.dart';
import '../../../../core/services/reciever_service.dart';
import '../../events/controllers/events_controller.dart';
import '../../tasks/controllers/task_controller.dart';

class ScheduleController extends GetxController {
  final SupabaseClient? _supabaseOverride;
  final TaskRepository? _taskRepoOverride;
  final EventRepository? _eventRepoOverride;

  ScheduleController({
    SupabaseClient? supabase,
    TaskRepository? taskRepository,
    EventRepository? eventRepository,
  })  : _supabaseOverride = supabase,
        _taskRepoOverride = taskRepository,
        _eventRepoOverride = eventRepository;

  SupabaseClient get supabase => _supabaseOverride ?? Supabase.instance.client;

  TaskRepository get _taskRepo =>
      _taskRepoOverride ??
      (Get.isRegistered<TaskRepository>()
          ? Get.find<TaskRepository>()
          : TaskRepository());

  EventRepository get _eventRepo =>
      _eventRepoOverride ??
      (Get.isRegistered<EventRepository>()
          ? Get.find<EventRepository>()
          : EventRepository());

  final RxList<TimelineItem> timeline = <TimelineItem>[].obs;
  final RxBool loading = false.obs;
  final selectedDate = DateTime.now().obs;

  int _requestGeneration = 0;

  // progress
  int get totalCount =>
      timeline.where((e) => e.type == TimelineType.task).length;

  int get completedCount =>
      timeline
          .where((e) => e.type == TimelineType.task && e.isCompleted)
          .length;

  /// Resets all user-scoped state (invoked on logout).
  void resetState() {
    _requestGeneration++;
    timeline.clear();
    loading.value = false;
    selectedDate.value = DateTime.now();
  }

  /// Projects [tasks] and [events] onto [day] using an exact `[startOfDay, endOfDay)`
  /// boundary so previous-day timestamps never leak across midnight and repeating
  /// tasks are sorted / marked `isPast` against [day]'s date.
  static List<TimelineItem> buildTimelineForDay({
    required DateTime day,
    required List<TaskModel> tasks,
    required List<EventModel> events,
  }) {
    final startOfDay = DateTime(day.year, day.month, day.day);
    final endOfDay = DateTime(day.year, day.month, day.day + 1);
    final dayKey = DateFormat('yyyy-MM-dd').format(startOfDay);

    final taskItems = <TimelineItem>[];
    for (final task in tasks) {
      if (task.datetime == null) continue;
      if (!shouldAppearOnDay(task, startOfDay)) continue;

      final parsed = DateTime.tryParse(task.datetime!)?.toLocal();
      if (parsed == null) continue;
      // Project repeating tasks onto the selected day so sorting and isPast match the UI.
      final projectedTime = DateTime(
        startOfDay.year,
        startOfDay.month,
        startOfDay.day,
        parsed.hour,
        parsed.minute,
        parsed.second,
      );

      taskItems.add(
        TimelineItem(
          type: TimelineType.task,
          id: task.id ?? 0,
          title: task.title,
          time: projectedTime,
          alarmEnabled: task.alarmEnabled,
          isCompleted: task.repeatType == 'none'
              ? task.isCompleted
              : task.completedDates.contains(dayKey),
        ),
      );
    }

    final eventItems = <TimelineItem>[];
    for (final event in events) {
      final localTime = event.eventTime.toLocal();
      if (!localTime.isBefore(startOfDay) && localTime.isBefore(endOfDay)) {
        eventItems.add(
          TimelineItem(
            type: TimelineType.event,
            id: event.id ?? 0,
            title: event.title,
            time: localTime,
          ),
        );
      }
    }

    return [...taskItems, ...eventItems]
      ..sort((a, b) => a.time.compareTo(b.time));
  }

  /// Visibility rules for a task on [day].
  static bool shouldAppearOnDay(TaskModel task, DateTime day) {
    if (task.datetime == null) return false;

    final taskStart = DateTime.tryParse(task.datetime!)?.toLocal();
    if (taskStart == null) return false;
    final taskStartDate = DateTime(
      taskStart.year,
      taskStart.month,
      taskStart.day,
    );
    final targetDate = DateTime(day.year, day.month, day.day);

    // Never show before task start date
    if (targetDate.isBefore(taskStartDate)) return false;

    switch (task.repeatType) {
      case 'none':
        return _sameDay(taskStartDate, targetDate);

      case 'tomorrow':
        final tomorrow = taskStartDate.add(const Duration(days: 1));
        return _sameDay(taskStartDate, targetDate) ||
            _sameDay(tomorrow, targetDate);

      case 'daily':
        return true;

      case 'weekly':
        return taskStartDate.weekday == targetDate.weekday;

      case 'custom':
        final weekday = _weekday(targetDate.weekday);
        final normalizedDays =
            task.repeatDays.map((d) => d.toLowerCase().trim()).toList();
        return normalizedDays.contains(weekday);

      default:
        return false;
    }
  }

  static String _weekday(int d) =>
      ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'][d - 1];

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  // loading data with request-generation guard against rapid date switches
  Future<void> loadForCurrentUser(DateTime day) async {
    final user = supabase.auth.currentUser;
    if (user == null) return;

    final generation = ++_requestGeneration;
    loading.value = true;
    timeline.clear();

    try {
      final startOfDay = DateTime(day.year, day.month, day.day);
      final endOfDay = DateTime(day.year, day.month, day.day + 1);

      final tasks = await _taskRepo.getTasks(user.id);
      if (generation != _requestGeneration) return;

      final events = await _eventRepo.getEvents(
        user.id,
        from: startOfDay,
        to: endOfDay,
      );
      if (generation != _requestGeneration) return;

      timeline.assignAll(
        buildTimelineForDay(
          day: startOfDay,
          tasks: tasks,
          events: events,
        ),
      );
    } catch (e) {
      debugPrint('❌ Schedule load error: $e');
    } finally {
      if (generation == _requestGeneration) {
        loading.value = false;
      }
    }
  }

  // complete task via TaskRepository (keeping cache & TaskController in sync)
  Future<bool> markTaskCompleted(TimelineItem item) async {
    if (item.type != TimelineType.task) return false;
    final user = supabase.auth.currentUser;
    if (user == null) return false;

    try {
      final dayKey = DateFormat('yyyy-MM-dd').format(selectedDate.value);
      final tasks = await _taskRepo.getTasks(user.id);
      TaskModel? existing;
      for (final t in tasks) {
        if (t.id == item.id) {
          existing = t;
          break;
        }
      }
      if (existing == null) {
        final refreshed = await _taskRepo.getTasks(user.id, forceRemote: true);
        for (final t in refreshed) {
          if (t.id == item.id) {
            existing = t;
            break;
          }
        }
      }
      if (existing == null) return false;

      final updatedModel = TaskRepository.applyCompletionForDay(existing, dayKey);
      final saved = await _taskRepo.updateTask(item.id, updatedModel);
      if (saved == null) return false;

      // Sync TaskController in-memory list if registered
      if (Get.isRegistered<TaskController>()) {
        final taskCtrl = Get.find<TaskController>();
        final idx = taskCtrl.tasks.indexWhere((t) => t.id == saved.id);
        if (idx != -1) {
          taskCtrl.tasks[idx] = saved;
          taskCtrl.tasks.refresh();
        }
      }

      // Cancel native alarm (or stop active ring/snooze for repeating tasks) only after DB write succeeds.
      if (saved.id != null) {
        if (saved.repeatType == 'none' && saved.alarmEnabled) {
          await NativeAlarmService.cancel(saved.id!.toString());
        } else if (saved.repeatType != 'none') {
          await NativeAlarmService.stopActiveAlarm(alarmId: saved.id!.toString());
        }
      }

      // Notify caregiver immediately that today's dose was completed.
      try {
        final caregiverId = await ReceiverService.getLinkedCaregiverId();
        if (caregiverId != null && caregiverId.isNotEmpty) {
          await FcmService.sendNotification(
            receiverId: caregiverId,
            title: 'Dose Taken',
            body: 'Receiver completed: ${saved.title}',
            type: 'task_completed',
          );
        }
      } catch (_) {}

      final index = timeline.indexWhere(
        (t) => t.id == item.id && t.type == item.type,
      );
      if (index != -1) {
        timeline[index] = timeline[index].copyWith(isCompleted: true);
      }
      return true;
    } catch (e) {
      debugPrint('markTaskCompleted error: $e');
      return false;
    }
  }

  // delete task or event via Repository (cancels alarm only after DB delete succeeds)
  Future<bool> deleteItem(TimelineItem item) async {
    final user = supabase.auth.currentUser;
    if (user == null) return false;

    try {
      final bool deleted;
      if (item.type == TimelineType.task) {
        deleted = await _taskRepo.deleteTask(item.id, user.id);
      } else {
        deleted = await _eventRepo.deleteEvent(item.id, user.id);
      }

      if (!deleted) {
        AppSnackbar.show(
          'Delete Failed',
          'Could not delete item. Please check your connection.',
          snackPosition: SnackPosition.BOTTOM,
        );
        return false;
      }

      timeline.removeWhere((t) => t.id == item.id && t.type == item.type);

      if (item.type == TimelineType.task) {
        if (Get.isRegistered<TaskController>()) {
          Get.find<TaskController>().tasks.removeWhere((t) => t.id == item.id);
        }
        await NativeAlarmService.cancel(item.id.toString());
      } else {
        if (Get.isRegistered<EventsController>()) {
          Get.find<EventsController>().events.removeWhere((e) => e.id == item.id);
        }
        await NativeAlarmService.cancel('event_${item.id}');
      }

      return true;
    } catch (e) {
      debugPrint('deleteItem error: $e');
      return false;
    }
  }
}
