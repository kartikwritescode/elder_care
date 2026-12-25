import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../core/models/task_model.dart';
import '../../../core/repositories/task_repository.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../../core/services/fcm_service.dart';
import '../../../core/services/reciever_service.dart';

class TaskController extends GetxController {
  final SupabaseClient? _supabaseOverride;
  final TaskRepository? _taskRepoOverride;

  TaskController({
    SupabaseClient? supabase,
    TaskRepository? taskRepository,
  })  : _supabaseOverride = supabase,
        _taskRepoOverride = taskRepository;

  SupabaseClient get supabase => _supabaseOverride ?? Supabase.instance.client;

  String? get _currentUserId {
    try {
      return supabase.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  TaskRepository get taskRepo =>
      _taskRepoOverride ??
      (Get.isRegistered<TaskRepository>()
          ? Get.find<TaskRepository>()
          : TaskRepository());

  RxList<TaskModel> tasks = <TaskModel>[].obs;

  final titleController = TextEditingController();
  final dateController = TextEditingController();
  final dosageController = TextEditingController();
  final instructionsController = TextEditingController();

  DateTime? pickedDate;
  TimeOfDay? pickedTime;
  RxString repeatType = 'none'.obs;
  RxList<String> repeatDays = <String>[].obs;
  RxBool reminderEnabled = false.obs;
  RxBool isMedicine = false.obs;

  TaskModel? _lastDeletedTask;
  int? _lastDeletedIndex;

  int? editingId;
  String? currentReceiverId;
  int _loadGeneration = 0;
  bool _isSavingTask = false;
  static const int maxTitleLength = TaskModel.maxTitleLength;
  static const int maxDosageLength = TaskModel.maxDosageLength;
  static const int maxInstructionsLength = TaskModel.maxInstructionsLength;

  @override
  void onClose() {
    titleController.dispose();
    dateController.dispose();
    dosageController.dispose();
    instructionsController.dispose();
    super.onClose();
  }

  /// Resets all user-scoped state (invoked on logout since TaskController is permanent).
  void resetState() {
    _loadGeneration++;
    tasks.clear();
    clearForm();
    _lastDeletedTask = null;
    _lastDeletedIndex = null;
    currentReceiverId = null;
  }

  void clearForm() {
    titleController.clear();
    dateController.clear();
    dosageController.clear();
    instructionsController.clear();
    pickedDate = null;
    pickedTime = null;
    editingId = null;
    repeatType.value = 'none';
    repeatDays.clear();
    reminderEnabled.value = false;
    isMedicine.value = false;
  }

  DateTime? _combinedDateTime() {
    if (pickedDate == null && pickedTime == null) return null;
    final d = pickedDate ?? DateTime.now();
    final t = pickedTime ?? const TimeOfDay(hour: 9, minute: 0);
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  String? _formatLocalTime(TimeOfDay? t) {
    if (t == null) return null;
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return '$hh:$mm:00';
  }

  String? _nonEmptyText(TextEditingController c) {
    final trimmed = c.text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  void _warnIfRemoteSyncFailed(FcmSendResult res, String actionLabel) {
    if (res.isFailure) {
      debugPrint('Remote alarm $actionLabel failed: ${res.error}');
      AppSnackbar.show(
        'Saved Locally',
        "Saved on server — receiver's phone will sync when online.",
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 4),
      );
    }
  }

  bool showAlarmCheckbox() {
    return pickedDate != null && pickedTime != null;
  }

  void setPickedDate(DateTime d) {
    pickedDate = d;
    update();
  }

  void setPickedTime(TimeOfDay t) {
    pickedTime = t;
    pickedDate ??= DateTime.now();
    if (!isMedicine.value && !reminderEnabled.value) {
      reminderEnabled.value = true;
    }
    update();
  }

  Future<void> loadTasksForReceiver(String receiverId) async {
    final gen = ++_loadGeneration;
    currentReceiverId = receiverId;
    try {
      final list = await taskRepo.getTasks(
        receiverId,
        onCacheLoaded: (cachedList) {
          if (gen == _loadGeneration && !isClosed) {
            tasks.assignAll(cachedList);
          }
        },
      );
      if (gen != _loadGeneration || isClosed) return;
      tasks.assignAll(list);
    } catch (e) {
      debugPrint('loadTasks error: $e');
    }
  }

  Future<bool> addTask() async {
    if (_isSavingTask) return false;
    final trimmedTitle = titleController.text.trim();
    if (trimmedTitle.isEmpty) {
      AppSnackbar.show('Validation', 'Enter medicine/task name');
      return false;
    }
    if (trimmedTitle.length > maxTitleLength) {
      AppSnackbar.show('Validation', 'Task name must be $maxTitleLength characters or fewer');
      return false;
    }
    if (currentReceiverId == null) return false;

    final dt = _combinedDateTime();
    final dosage = _nonEmptyText(dosageController);
    final instructions = _nonEmptyText(instructionsController);
    if (dosage != null && dosage.length > maxDosageLength) {
      AppSnackbar.show('Validation', 'Dosage must be $maxDosageLength characters or fewer');
      return false;
    }
    if (instructions != null && instructions.length > maxInstructionsLength) {
      AppSnackbar.show(
        'Validation',
        'Instructions must be $maxInstructionsLength characters or fewer',
      );
      return false;
    }
    _isSavingTask = true;
    final model = TaskModel(
      receiverId: currentReceiverId!,
      title: trimmedTitle,
      datetime: dt?.toUtc().toIso8601String(),
      alarmEnabled: reminderEnabled.value,
      vibrate: reminderEnabled.value,
      taskType: isMedicine.value ? 'medicine' : 'normal',
      repeatType: repeatType.value,
      repeatDays: List<String>.from(repeatDays),
      dosage: dosage,
      instructions: instructions,
      localTime: _formatLocalTime(pickedTime),
    );

    try {
      final created = await taskRepo.createTask(model);

      if (created != null) {
        tasks.insert(0, created);

        final myUid = _currentUserId;
        final isReceiver = myUid == currentReceiverId;
        final updatedAtMs = DateTime.now().millisecondsSinceEpoch;

        if (reminderEnabled.value && dt != null) {
          if (isReceiver) {
            await NativeAlarmService.schedule(
              alarmId: created.id.toString(),
              dateTime: dt,
              title: created.title,
              dosage: dosage,
              instructions: instructions,
              repeatType: created.repeatType,
              repeatDays: created.repeatDays,
              localHour: dt.hour,
              localMinute: dt.minute,
              updatedAtMs: updatedAtMs,
              maxSnoozes: created.maxSnoozes,
              snoozeMinutes: created.snoozeMinutes,
            );
          } else {
            final res = await FcmService.sendRemoteAlarm(
              receiverId: currentReceiverId!,
              alarmId: created.id.toString(),
              time: dt,
              title: created.title,
              dosage: dosage,
              instructions: instructions,
              repeatType: created.repeatType,
              repeatDays: created.repeatDays,
              localHour: dt.hour,
              localMinute: dt.minute,
              updatedAtMs: updatedAtMs,
              maxSnoozes: created.maxSnoozes,
              snoozeMinutes: created.snoozeMinutes,
            );
            _warnIfRemoteSyncFailed(res, 'schedule');
            if (res.isFailure) {
              await FcmService.sendScheduleSync(
                receiverId: currentReceiverId!,
                taskId: created.id.toString(),
                minVersion: updatedAtMs,
              );
            }
          }
        }

        // Notify other party (batched across all linked caregivers)
        if (isReceiver) {
          final caregiverIds = await ReceiverService.getLinkedCaregiverIds();
          if (caregiverIds.isNotEmpty) {
            await FcmService.sendBatchNotification(
              receiverIds: caregiverIds,
              title: "Task Added",
              body: "Receiver added: ${created.title}",
              type: "task_added",
            );
          }
        } else {
          await FcmService.sendNotification(
            receiverId: currentReceiverId!,
            title: "New Task",
            body: "Caregiver added: ${created.title}",
            type: "task_added",
          );
        }

        clearForm();
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('addTask error: $e');
      return false;
    } finally {
      _isSavingTask = false;
    }
  }

  Future<bool> confirmEdit() async {
    if (_isSavingTask) return false;
    if (editingId == null || currentReceiverId == null) return false;
    final trimmedTitle = titleController.text.trim();
    if (trimmedTitle.isEmpty) {
      AppSnackbar.show('Validation', 'Enter medicine/task name');
      return false;
    }
    if (trimmedTitle.length > maxTitleLength) {
      AppSnackbar.show('Validation', 'Task name must be $maxTitleLength characters or fewer');
      return false;
    }

    final existing = tasks.firstWhereOrNull((t) => t.id == editingId);
    final dt = _combinedDateTime();
    final dosage = _nonEmptyText(dosageController);
    final instructions = _nonEmptyText(instructionsController);
    if (dosage != null && dosage.length > maxDosageLength) {
      AppSnackbar.show('Validation', 'Dosage must be $maxDosageLength characters or fewer');
      return false;
    }
    if (instructions != null && instructions.length > maxInstructionsLength) {
      AppSnackbar.show(
        'Validation',
        'Instructions must be $maxInstructionsLength characters or fewer',
      );
      return false;
    }
    _isSavingTask = true;
    final model = TaskModel(
      id: editingId,
      receiverId: currentReceiverId!,
      title: trimmedTitle,
      datetime: dt?.toUtc().toIso8601String(),
      alarmEnabled: reminderEnabled.value,
      vibrate: reminderEnabled.value,
      taskType: isMedicine.value ? 'medicine' : 'normal',
      repeatType: repeatType.value,
      repeatDays: List<String>.from(repeatDays),
      isCompleted: existing?.isCompleted ?? false,
      completedDates: existing != null
          ? List<String>.from(existing.completedDates)
          : const [],
      createdAt: existing?.createdAt,
      dosage: dosage,
      instructions: instructions,
      localTime: _formatLocalTime(pickedTime),
      timezoneId: existing?.timezoneId,
      maxSnoozes: existing?.maxSnoozes ?? 3,
      snoozeMinutes: existing?.snoozeMinutes ?? 10,
    );

    try {
      final updated = await taskRepo.updateTask(editingId!, model);

      if (updated != null) {
        final idx = tasks.indexWhere((t) => t.id == updated.id);
        if (idx != -1) {
          tasks[idx] = updated;
          tasks.refresh();
        }

        final myUid = _currentUserId;
        final isReceiver = myUid == currentReceiverId;
        final updatedAtMs = DateTime.now().millisecondsSinceEpoch;

        // Send a SINGLE versioned schedule or cancel command (no cancel+schedule race).
        if (reminderEnabled.value && dt != null) {
          if (isReceiver) {
            await NativeAlarmService.cancel(updated.id.toString());
            await NativeAlarmService.schedule(
              alarmId: updated.id.toString(),
              dateTime: dt,
              title: updated.title,
              dosage: dosage,
              instructions: instructions,
              repeatType: updated.repeatType,
              repeatDays: updated.repeatDays,
              localHour: dt.hour,
              localMinute: dt.minute,
              updatedAtMs: updatedAtMs,
              maxSnoozes: updated.maxSnoozes,
              snoozeMinutes: updated.snoozeMinutes,
            );
          } else {
            final res = await FcmService.sendRemoteAlarm(
              receiverId: currentReceiverId!,
              alarmId: updated.id.toString(),
              time: dt,
              title: updated.title,
              dosage: dosage,
              instructions: instructions,
              repeatType: updated.repeatType,
              repeatDays: updated.repeatDays,
              localHour: dt.hour,
              localMinute: dt.minute,
              updatedAtMs: updatedAtMs,
              maxSnoozes: updated.maxSnoozes,
              snoozeMinutes: updated.snoozeMinutes,
            );
            _warnIfRemoteSyncFailed(res, 'edit');
            if (res.isFailure) {
              await FcmService.sendScheduleSync(
                receiverId: currentReceiverId!,
                taskId: updated.id.toString(),
                minVersion: updatedAtMs,
              );
            }
          }
        } else {
          if (isReceiver) {
            await NativeAlarmService.cancel(updated.id.toString());
          } else {
            final res = await FcmService.sendRemoteAlarm(
              receiverId: currentReceiverId!,
              alarmId: updated.id.toString(),
              time: DateTime.now(),
              title: '',
              updatedAtMs: updatedAtMs,
              isCancel: true,
            );
            _warnIfRemoteSyncFailed(res, 'disable');
          }
        }
        clearForm();
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('confirmEdit error: $e');
      return false;
    } finally {
      _isSavingTask = false;
    }
  }

  Future<void> deleteTaskConfirmed(TaskModel task) async {
    if (task.id == null || currentReceiverId == null) return;
    try {
      final deleted = await taskRepo.deleteTask(task.id!, currentReceiverId!);
      if (!deleted) {
        AppSnackbar.show(
          'Delete Failed',
          'Could not delete task. Please check your connection.',
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }
      tasks.removeWhere((t) => t.id == task.id);

      final myUid = _currentUserId;
      final isReceiver = myUid == currentReceiverId;
      final updatedAtMs = DateTime.now().millisecondsSinceEpoch;

      if (isReceiver) {
        await NativeAlarmService.cancel(task.id!.toString());
        final caregiverIds = await ReceiverService.getLinkedCaregiverIds();
        if (caregiverIds.isNotEmpty) {
          await FcmService.sendBatchNotification(
            receiverIds: caregiverIds,
            title: "Task Deleted",
            body: "Receiver deleted: ${task.title}",
            type: "task_deleted",
          );
        }
      } else if (currentReceiverId != null) {
        final res = await FcmService.sendRemoteAlarm(
          receiverId: currentReceiverId!,
          alarmId: task.id.toString(),
          time: DateTime.now(),
          title: "",
          updatedAtMs: updatedAtMs,
          isCancel: true,
        );
        _warnIfRemoteSyncFailed(res, 'delete');

        await FcmService.sendNotification(
          receiverId: currentReceiverId!,
          title: "Task Removed",
          body: "Caregiver removed: ${task.title}",
          type: "task_deleted",
        );
      }
      AppSnackbar.show('Deleted', 'Task removed');
    } catch (e) {
      debugPrint('deleteTask error: $e');
      AppSnackbar.show(
        'Delete Failed',
        'Could not delete task. Please check your connection.',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  /// Deletes via [TaskRepository] BEFORE cancelling alarms or sending FCMs.
  Future<void> deleteTaskWithUndo(TaskModel task, int index) async {
    final receiverId = currentReceiverId ?? task.receiverId;
    if (task.id == null || receiverId.isEmpty) return;
    final actualIndex = (index >= 0 &&
            index < tasks.length &&
            tasks[index].id == task.id)
        ? index
        : tasks.indexWhere((t) => t.id == task.id);
    if (actualIndex == -1) return;

    _lastDeletedTask = task;
    _lastDeletedIndex = actualIndex;
    tasks.removeAt(actualIndex);

    try {
      final deleted = await taskRepo.deleteTask(task.id!, receiverId);
      if (!deleted) {
        if (!tasks.contains(task)) {
          tasks.insert(index.clamp(0, tasks.length), task);
        }
        _lastDeletedTask = null;
        _lastDeletedIndex = null;
        AppSnackbar.show(
          'Error',
          'Could not delete task',
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }

      final myUid = _currentUserId;
      final isReceiver = myUid == receiverId;
      final updatedAtMs = DateTime.now().millisecondsSinceEpoch;
      if (isReceiver) {
        await NativeAlarmService.cancel(task.id!.toString());
      } else {
        final res = await FcmService.sendRemoteAlarm(
          receiverId: receiverId,
          alarmId: task.id.toString(),
          time: DateTime.now(),
          title: "",
          updatedAtMs: updatedAtMs,
          isCancel: true,
        );
        _warnIfRemoteSyncFailed(res, 'delete');
      }

      AppSnackbar.show(
        'Task deleted',
        task.title,
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: 'UNDO',
          textColor: Colors.white,
          onPressed: undoDelete,
        ),
        backgroundColor: Colors.black87,
        colorText: Colors.white,
      );
    } catch (e) {
      debugPrint('deleteTaskWithUndo error: $e');
      if (!tasks.contains(task)) {
        tasks.insert(index.clamp(0, tasks.length), task);
      }
      _lastDeletedTask = null;
      _lastDeletedIndex = null;
      AppSnackbar.show(
        'Error',
        'Could not delete task',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  /// Restores the last deleted task via [TaskRepository] with bounded index insertion.
  Future<void> undoDelete() async {
    final restored = _lastDeletedTask;
    final restoredIndex = _lastDeletedIndex;
    if (restored == null || restoredIndex == null) return;
    _lastDeletedTask = null;
    _lastDeletedIndex = null;

    if (Get.isSnackbarOpen) {
      Get.closeCurrentSnackbar();
    }

    final modelWithoutId = TaskModel(
      receiverId: restored.receiverId,
      title: restored.title,
      datetime: restored.datetime,
      alarmEnabled: restored.alarmEnabled,
      vibrate: restored.vibrate,
      repeatType: restored.repeatType,
      repeatDays: List<String>.from(restored.repeatDays),
      isCompleted: restored.isCompleted,
      completedDates: List<String>.from(restored.completedDates),
      createdAt: restored.createdAt,
      taskType: restored.taskType,
      dosage: restored.dosage,
      instructions: restored.instructions,
      localTime: restored.localTime,
      timezoneId: restored.timezoneId,
      maxSnoozes: restored.maxSnoozes,
      snoozeMinutes: restored.snoozeMinutes,
    );

    try {
      final recreated = await taskRepo.createTask(modelWithoutId);
      if (recreated != null) {
        tasks.insert(restoredIndex.clamp(0, tasks.length), recreated);

        if (recreated.alarmEnabled && recreated.datetime != null) {
          final dt = DateTime.tryParse(recreated.datetime!)?.toLocal();
          if (dt != null) {
          final receiverId = currentReceiverId ?? recreated.receiverId;
          final isReceiver = _currentUserId == receiverId;
          final updatedAtMs = DateTime.now().millisecondsSinceEpoch;

          if (isReceiver) {
            await NativeAlarmService.schedule(
              alarmId: recreated.id.toString(),
              dateTime: dt,
              title: recreated.title,
              dosage: recreated.dosage,
              instructions: recreated.instructions,
              repeatType: recreated.repeatType,
              repeatDays: recreated.repeatDays,
              localHour: dt.hour,
              localMinute: dt.minute,
              updatedAtMs: updatedAtMs,
              maxSnoozes: recreated.maxSnoozes,
              snoozeMinutes: recreated.snoozeMinutes,
            );
          } else {
            final res = await FcmService.sendRemoteAlarm(
              receiverId: receiverId,
              alarmId: recreated.id.toString(),
              time: dt,
              title: recreated.title,
              dosage: recreated.dosage,
              instructions: recreated.instructions,
              repeatType: recreated.repeatType,
              repeatDays: recreated.repeatDays,
              localHour: dt.hour,
              localMinute: dt.minute,
              updatedAtMs: updatedAtMs,
              maxSnoozes: recreated.maxSnoozes,
              snoozeMinutes: recreated.snoozeMinutes,
            );
            _warnIfRemoteSyncFailed(res, 'restore');
          }
          }
        }
      } else {
        AppSnackbar.show(
          'Undo Failed',
          'Could not restore task. Please check your connection.',
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    } catch (e) {
      debugPrint('undoDelete error: $e');
      AppSnackbar.show(
        'Undo Failed',
        'Could not restore task. Please check your connection.',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  /// Marks a task complete via [TaskRepository] BEFORE cancelling alarms or sending FCMs.
  /// Repeating tasks append [dayKey] (defaults to today) to `completed_dates`
  /// instead of setting `is_completed = true`.
  Future<bool> markTaskCompleted(
    TaskModel task,
    int index, {
    DateTime? completionDate,
    bool showFeedback = true,
  }) async {
    final isRepeating = task.repeatType != 'none';
    final dayKey = DateFormat('yyyy-MM-dd').format(completionDate ?? DateTime.now());
    final updatedModel = TaskRepository.applyCompletionForDay(task, dayKey);

    final actualIndex = (index >= 0 &&
            index < tasks.length &&
            tasks[index].id == task.id)
        ? index
        : (task.id != null ? tasks.indexWhere((t) => t.id == task.id) : -1);

    if (!isRepeating && actualIndex != -1) {
      tasks.removeAt(actualIndex);
    }

    try {
      TaskModel? saved;
      if (task.id != null) {
        saved = await taskRepo.updateTask(task.id!, updatedModel);
        if (saved == null) {
          if (!isRepeating && !tasks.contains(task)) {
            tasks.insert(index.clamp(0, tasks.length), task);
          }
          if (showFeedback) {
            AppSnackbar.show(
              'Error',
              'Failed to complete task',
              snackPosition: SnackPosition.BOTTOM,
            );
          }
          return false;
        }
      }

      if (isRepeating && saved != null) {
        if (index >= 0 && index < tasks.length && tasks[index].id == saved.id) {
          tasks[index] = saved;
          tasks.refresh();
        } else {
          final existingIdx = tasks.indexWhere((t) => t.id == saved!.id);
          if (existingIdx != -1) {
            tasks[existingIdx] = saved;
            tasks.refresh();
          }
        }
      }

      final receiverId = currentReceiverId ?? task.receiverId;
      final myUid = _currentUserId;
      final isReceiver = myUid == receiverId;

      if (task.id != null && myUid != null) {
        if (isReceiver) {
          if (!isRepeating) {
            await NativeAlarmService.cancel(task.id!.toString());
          } else {
            // Stop any active ringing alarm / snooze for today without deleting future repeats.
            await NativeAlarmService.stopActiveAlarm(alarmId: task.id!.toString());
          }
          final caregiverIds = await ReceiverService.getLinkedCaregiverIds();
          if (caregiverIds.isNotEmpty) {
            await FcmService.sendBatchNotification(
              receiverIds: caregiverIds,
              title: "Dose Taken",
              body: "Receiver completed: ${task.title}",
              type: "task_completed",
            );
          }
        } else if (!isRepeating) {
          await FcmService.sendRemoteAlarm(
            receiverId: receiverId,
            alarmId: task.id.toString(),
            time: DateTime.now(),
            title: "",
            isCancel: true,
          );
        }
      }

      if (showFeedback) {
        _showSafeSnackbar('Task completed', task.title);
      }
      return true;
    } catch (e) {
      debugPrint('markTaskCompleted error: $e');
      if (!isRepeating && !tasks.contains(task)) {
        tasks.insert(index.clamp(0, tasks.length), task);
      }
      if (showFeedback) {
        _showSafeSnackbar('Error', 'Failed to complete task');
      }
      return false;
    }
  }

  void _showSafeSnackbar(String title, String message) {
    final ctx = Get.context;
    final messenger = ctx != null ? ScaffoldMessenger.maybeOf(ctx) : null;
    if (messenger != null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('$title: $message')));
      return;
    }
    try {
      AppSnackbar.show(
        title,
        message,
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (e) {
      debugPrint('Snackbar skipped: $e');
    }
  }

  void startEdit(TaskModel t) {
    editingId = t.id;
    titleController.text = t.title;
    dosageController.text = t.dosage ?? '';
    instructionsController.text = t.instructions ?? '';
    repeatType.value = t.repeatType;
    repeatDays.assignAll(t.repeatDays);
    reminderEnabled.value = t.alarmEnabled;
    isMedicine.value = t.taskType == 'medicine';

    if (t.datetime != null) {
      try {
        final dt = DateTime.parse(t.datetime!).toLocal();
        pickedDate = DateTime(dt.year, dt.month, dt.day);
        pickedTime = TimeOfDay(hour: dt.hour, minute: dt.minute);
        dateController.text = dt.toIso8601String();
      } catch (_) {
        pickedDate = null;
        pickedTime = null;
        dateController.clear();
      }
    } else {
      pickedDate = null;
      pickedTime = null;
      dateController.clear();
    }
  }
}
