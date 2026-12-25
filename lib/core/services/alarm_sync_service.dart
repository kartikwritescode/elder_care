import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../modules/care_receiver/controllers/schedule_controller.dart';
import '../../modules/events/controllers/events_controller.dart';
import '../../modules/tasks/controllers/task_controller.dart';
import '../models/event_model.dart';
import '../models/task_model.dart';
import '../repositories/event_repository.dart';
import '../repositories/task_repository.dart';
import 'app_logger.dart';
import 'fcm_service.dart';
import 'native_alarm_service.dart';
import 'reciever_service.dart';
import 'repeat_schedule_helper.dart';

/// Server-to-device alarm reconciliation, durable dose-outbox flushing,
/// and device alarm-health reporting.
class AlarmSyncService {
  AlarmSyncService._();

  static final Rxn<AlarmReadiness> latestReadiness = Rxn<AlarmReadiness>();
  static bool _isFlushingOutbox = false;
  static bool _pendingOutboxFlush = false;
  static bool _isSyncingSchedules = false;
  static bool _pendingResync = false;
  static String? _pendingResyncUserId;
  static SupabaseClient? _pendingResyncSupabase;
  static TaskRepository? _pendingResyncTaskRepo;
  static EventRepository? _pendingResyncEventRepo;
  static bool _pendingResyncNotifyControllers = true;
  static bool _pendingResyncNativeAlarms = true;

  /// Normalizes any legacy nested snooze ID (`snooze_snooze_42`, `snooze:42`)
  /// back to the canonical root ID (`42`).
  static String normalizeRootId(String rawId) {
    var current = rawId.trim();
    while (current.startsWith('snooze_') || current.startsWith('snooze:')) {
      if (current.startsWith('snooze_')) {
        current = current.substring('snooze_'.length);
      } else {
        current = current.substring('snooze:'.length);
      }
    }
    return current;
  }

  /// Computes the next valid trigger time for [task] in local wall-clock time.
  /// Delegates to the shared [RepeatScheduleHelper].
  static DateTime? computeNextTriggerTime(
    TaskModel task, {
    DateTime? now,
    Duration pastGrace = const Duration(minutes: 5),
  }) =>
      RepeatScheduleHelper.computeNextTriggerTime(
        task,
        now: now,
        pastGrace: pastGrace,
      );

  /// Reconciles all active tasks & upcoming events from Supabase into native AlarmManager.
  /// Fixes reinstall, new phone, Force Stop relaunch, and missed offline FCM pushes.
  ///
  /// When [notifyControllers] is true, immediately updates registered
  /// `TaskController`, `EventsController`, and `ScheduleController` instances
  /// from the fetched data so the UI stays fresh with zero duplicate queries.
  static Future<Map<String, int>> syncAllAlarmsToDevice({
    required String userId,
    SupabaseClient? supabase,
    TaskRepository? taskRepo,
    EventRepository? eventRepo,
    List<TaskModel>? tasksOverride,
    List<EventModel>? eventsOverride,
    bool notifyControllers = true,
    bool syncNativeAlarms = true,
  }) async {
    if (userId.isEmpty) return const {};
    if (_isSyncingSchedules) {
      // Queue a trailing pass instead of silently dropping overlapping schedule updates.
      _pendingResync = true;
      _pendingResyncUserId = userId;
      _pendingResyncSupabase = supabase;
      _pendingResyncTaskRepo = taskRepo;
      _pendingResyncEventRepo = eventRepo;
      _pendingResyncNotifyControllers = notifyControllers;
      _pendingResyncNativeAlarms = syncNativeAlarms;
      return const {};
    }
    _isSyncingSchedules = true;
    try {
      final resolvedTaskRepo = taskRepo ??
          (Get.isRegistered<TaskRepository>()
              ? Get.find<TaskRepository>()
              : TaskRepository(supabase: supabase));
      final resolvedEventRepo = eventRepo ??
          (Get.isRegistered<EventRepository>()
              ? Get.find<EventRepository>()
              : EventRepository(supabase: supabase));

      final tasks = tasksOverride ??
          await resolvedTaskRepo.getTasks(userId, forceRemote: true);
      final events = eventsOverride ??
          await resolvedEventRepo.getEvents(userId, forceRemote: true);

      final tasksFresh = tasksOverride != null || resolvedTaskRepo.lastError == null;
      final eventsFresh = eventsOverride != null || resolvedEventRepo.lastError == null;

      if (notifyControllers) {
        _notifyScheduleControllers(
          userId: userId,
          tasks: tasks,
          events: events,
          tasksFresh: tasksFresh,
          eventsFresh: eventsFresh,
        );
      }

      if (!syncNativeAlarms) {
        return const {'tasks': 0, 'events': 0};
      }

      final now = DateTime.now();
      final snapshot = <Map<String, dynamic>>[];

      for (final t in tasks) {
        if (t.id == null) continue;
        final next = computeNextTriggerTime(t, now: now);
        if (next == null) continue;
        snapshot.add({
          'alarmId': t.id.toString(),
          'triggerTime': next.millisecondsSinceEpoch,
          'title': t.title,
          'dosage': t.dosage,
          'instructions': t.instructions,
          'repeatType': t.repeatType,
          'repeatDays': t.repeatDays,
          'localHour': next.hour,
          'localMinute': next.minute,
          'timezoneId': t.timezoneId,
          'updatedAtMs': t.updatedAt != null
              ? DateTime.tryParse(t.updatedAt!)?.millisecondsSinceEpoch
              : null,
          'maxSnoozes': t.maxSnoozes,
          'snoozeMinutes': t.snoozeMinutes,
        });
      }

      for (final e in events) {
        if (e.id == null) continue;
        final localTime = e.eventTime.toLocal();
        if (localTime.isBefore(now.subtract(const Duration(minutes: 5)))) {
          continue;
        }
        snapshot.add({
          'alarmId': 'event_${e.id}',
          'triggerTime': localTime.millisecondsSinceEpoch,
          'title': e.title,
          'instructions': e.notes.trim().isNotEmpty ? e.notes.trim() : null,
          'repeatType': 'none',
          'repeatDays': const <String>[],
          'localHour': localTime.hour,
          'localMinute': localTime.minute,
          'maxSnoozes': 2,
          'snoozeMinutes': 10,
        });
      }

      return await NativeAlarmService.syncScheduleSnapshot(snapshot);
    } catch (e) {
      debugPrint('AlarmSyncService.syncAllAlarmsToDevice error: $e');
      return const {};
    } finally {
      _isSyncingSchedules = false;
      if (_pendingResync) {
        final nextUid = _pendingResyncUserId;
        final nextSupa = _pendingResyncSupabase;
        final nextTaskRepo = _pendingResyncTaskRepo;
        final nextEventRepo = _pendingResyncEventRepo;
        final nextNotify = _pendingResyncNotifyControllers;
        final nextSyncNative = _pendingResyncNativeAlarms;
        _pendingResync = false;
        _pendingResyncUserId = null;
        _pendingResyncSupabase = null;
        _pendingResyncTaskRepo = null;
        _pendingResyncEventRepo = null;
        if (nextUid != null && nextUid.isNotEmpty) {
          await syncAllAlarmsToDevice(
            userId: nextUid,
            supabase: nextSupa,
            taskRepo: nextTaskRepo,
            eventRepo: nextEventRepo,
            notifyControllers: nextNotify,
            syncNativeAlarms: nextSyncNative,
          );
        }
      }
    }
  }

  static void _notifyScheduleControllers({
    required String userId,
    required List<TaskModel> tasks,
    required List<EventModel> events,
    required bool tasksFresh,
    required bool eventsFresh,
  }) {
    List<TaskModel> effectiveTasks = tasks;
    List<EventModel> effectiveEvents = events;
    bool didUpdateAny = false;

    if (Get.isRegistered<TaskController>()) {
      final taskCtrl = Get.find<TaskController>();
      final matchesUser =
          taskCtrl.currentReceiverId == null || taskCtrl.currentReceiverId == userId;
      if (!taskCtrl.isClosed && matchesUser) {
        if (tasksFresh) {
          taskCtrl.currentReceiverId ??= userId;
          taskCtrl.tasks.assignAll(tasks);
          didUpdateAny = true;
          debugPrint('📋 [AlarmSyncService] Updated TaskController (${tasks.length} tasks)');
        } else {
          effectiveTasks = taskCtrl.tasks.toList();
        }
      }
    }

    if (Get.isRegistered<EventsController>()) {
      final eventsCtrl = Get.find<EventsController>();
      final matchesUser =
          eventsCtrl.currentReceiverId == null || eventsCtrl.currentReceiverId == userId;
      if (!eventsCtrl.isClosed && matchesUser) {
        if (eventsFresh) {
          eventsCtrl.currentReceiverId ??= userId;
          eventsCtrl.events.assignAll(events);
          didUpdateAny = true;
          debugPrint('📅 [AlarmSyncService] Updated EventsController (${events.length} events)');
        } else {
          effectiveEvents = eventsCtrl.events.toList();
        }
      }
    }

    if (didUpdateAny && Get.isRegistered<ScheduleController>()) {
      final schedCtrl = Get.find<ScheduleController>();
      if (!schedCtrl.isClosed) {
        schedCtrl.timeline.assignAll(
          ScheduleController.buildTimelineForDay(
            day: schedCtrl.selectedDate.value,
            tasks: effectiveTasks,
            events: effectiveEvents,
          ),
        );
      }
    }
  }

  /// Parses whether a `record_dose_event` RPC response indicates a duplicate replay.
  @visibleForTesting
  static bool isDuplicateRpcResponse(dynamic response) {
    if (response is Map) {
      if (response['duplicate'] == true || response['is_duplicate'] == true) {
        return true;
      }
      if (response.containsKey('inserted') && response['inserted'] == false) {
        return true;
      }
    }
    return false;
  }

  /// Flushes the durable native dose outbox (`taken`, `snoozed`, `dismissed`, `missed`)
  /// using `record_dose_event` RPC when deployed, with clean fallback to `tasks.completed_dates`
  /// preserving the event's original `local_date` (avoiding midnight mis-attribution).
  ///
  /// Uses atomic native-backed `in_flight` leases and per-`client_event_id` notification
  /// claims so concurrent native (`AlarmSyncHelper`) and Flutter (`AlarmSyncService`)
  /// flushers can never double-send Caregiver FCM pushes.
  static Future<bool> flushPendingDoseEvents({
    required SupabaseClient supabase,
    required String userId,
    TaskRepository? taskRepo,
    Future<List<TaskModel>> Function()? loadRemoteTasksOnce,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    return flushPendingDoseEventsWithAdapters(
      userId: userId,
      claimEvents: () => NativeAlarmService.claimPendingDoseEvents(),
      releaseClaims: (ids) => NativeAlarmService.releaseDoseEventClaims(ids),
      clearEvents: (ids) => NativeAlarmService.clearPendingDoseEvents(ids),
      claimNotification: (eid) => NativeAlarmService.tryClaimDoseNotification(eid),
      releaseNotification: (eid) => NativeAlarmService.releaseDoseNotificationClaim(eid),
      getCaregiverIds: () => ReceiverService.getLinkedCaregiverIds().timeout(timeout),
      sendBatchOutcomeNotification: ({
        required List<String> caregiverIds,
        required String title,
        required String action,
        required String alarmId,
        required int snoozeCount,
        required String clientEventId,
      }) =>
          _notifyCaregiversOutcome(
            caregiverIds: caregiverIds,
            title: title,
            action: action,
            alarmId: alarmId,
            snoozeCount: snoozeCount,
            clientEventId: clientEventId,
          ),
      recordEventRpc: (params) => supabase
          .rpc('record_dose_event', params: params)
          .timeout(timeout),
      fallbackLegacySync: (taskId, action, localDate, actedAtMs, rootId) async {
        final resolvedRepo = taskRepo ??
            (Get.isRegistered<TaskRepository>()
                ? Get.find<TaskRepository>()
                : TaskRepository(supabase: supabase));
        if (taskId != null && action == 'taken') {
          final remoteTasks = loadRemoteTasksOnce != null
              ? await loadRemoteTasksOnce()
              : await resolvedRepo
                  .getTasks(userId, forceRemote: true)
                  .timeout(timeout);
          final matching = remoteTasks.firstWhereOrNull((t) => t.id == taskId);
          if (matching != null && localDate.isNotEmpty) {
            final updated = TaskRepository.applyCompletionForDay(matching, localDate);
            final saved = await resolvedRepo.updateTask(taskId, updated).timeout(timeout);
            return saved != null;
          }
          return true;
        }
        if (taskId != null) return true;
        if (rootId.startsWith('event_')) return true;
        try {
          final updated = await supabase
              .from('alarm_instances')
              .update({
                'status': action == 'taken' ? 'acknowledged' : action,
                'acknowledged_at':
                    DateTime.fromMillisecondsSinceEpoch(actedAtMs, isUtc: true)
                        .toIso8601String(),
              })
              .eq('id', rootId)
              .select('id')
              .timeout(timeout);
          if ((updated as List).isEmpty) {
            AppLogger.warn(
              'AlarmSyncService',
              'alarm_instances update affected 0 rows for id=$rootId (RLS or missing row)',
            );
          }
          return true;
        } on PostgrestException catch (e) {
          return e.code == '22P02';
        } catch (_) {
          return false;
        }
      },
    );
  }

  /// Core single-owner idempotent outbox flush implementation (unit-testable).
  /// Supports trailing flush when invoked concurrently so dose events are never dropped.
  @visibleForTesting
  static Future<bool> flushPendingDoseEventsWithAdapters({
    required String userId,
    required Future<List<Map<String, dynamic>>> Function() claimEvents,
    required Future<void> Function(List<String> ids) releaseClaims,
    required Future<void> Function(List<String> ids) clearEvents,
    required Future<bool> Function(String clientEventId) claimNotification,
    required Future<void> Function(String clientEventId) releaseNotification,
    Future<String?> Function()? getCaregiverId,
    Future<List<String>> Function()? getCaregiverIds,
    Future<bool> Function({
      required String caregiverId,
      required String title,
      required String action,
      required String alarmId,
      required int snoozeCount,
      required String clientEventId,
    })? sendOutcomeNotification,
    Future<bool> Function({
      required List<String> caregiverIds,
      required String title,
      required String action,
      required String alarmId,
      required int snoozeCount,
      required String clientEventId,
    })? sendBatchOutcomeNotification,
    required Future<dynamic> Function(Map<String, dynamic> params) recordEventRpc,
    Future<bool> Function(
      int? taskId,
      String action,
      String localDate,
      int actedAtMs,
      String rootId,
    )? fallbackLegacySync,
  }) async {
    if (userId.isEmpty) return false;
    if (_isFlushingOutbox) {
      _pendingOutboxFlush = true;
      return false;
    }
    _isFlushingOutbox = true;

    bool anyTaskUpdated = false;
    final claimedEventIds = <String>[];
    final confirmedEventIds = <String>[];

    try {
      final pending = await claimEvents();
      if (pending.isEmpty) return false;

      for (final e in pending) {
        final eid = (e['client_event_id'] ?? '').toString();
        if (eid.isNotEmpty) claimedEventIds.add(eid);
      }

      List<String> caregiverIds = const [];
      try {
        if (getCaregiverIds != null) {
          caregiverIds = await getCaregiverIds();
        } else if (getCaregiverId != null) {
          final single = await getCaregiverId();
          if (single != null && single.isNotEmpty) caregiverIds = [single];
        }
      } catch (_) {}

      for (final event in pending) {
        final clientEventId = (event['client_event_id'] ?? '').toString();
        final rawRootId = (event['root_task_id'] ?? event['alarm_id'] ?? '').toString();
        final rootId = normalizeRootId(rawRootId);
        final action = (event['action'] ?? '').toString();
        final title = (event['title'] ?? 'Medication').toString();
        final scheduledForMs = (event['scheduled_for_ms'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch;
        final actedAtMs = (event['acted_at_ms'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch;
        final localDate = (event['local_date'] ?? '').toString();
        final snoozeCount = (event['snooze_count'] as num?)?.toInt() ?? 0;

        if (rootId.isEmpty) {
          if (clientEventId.isNotEmpty) confirmedEventIds.add(clientEventId);
          continue;
        }

        final taskId = int.tryParse(rootId);
        bool synced = false;
        bool isDuplicate = false;
        bool rpcMissing = false;

        if (taskId != null) {
          try {
            final rpcRes = await recordEventRpc({
              'p_task_id': taskId,
              'p_scheduled_for':
                  DateTime.fromMillisecondsSinceEpoch(scheduledForMs, isUtc: true)
                      .toIso8601String(),
              'p_local_date': localDate,
              'p_action': action,
              'p_acted_at':
                  DateTime.fromMillisecondsSinceEpoch(actedAtMs, isUtc: true)
                      .toIso8601String(),
              'p_snooze_count': snoozeCount,
              'p_client_event_id': clientEventId,
              'p_title_snapshot': title,
            });
            synced = true;
            isDuplicate = isDuplicateRpcResponse(rpcRes);
            if (action == 'taken' && !isDuplicate) anyTaskUpdated = true;
          } on PostgrestException catch (e) {
            if (e.code == 'PGRST202' || e.code == '42883') {
              rpcMissing = true;
            } else if (e.code == '23505') {
              synced = true;
              isDuplicate = true;
            } else {
              debugPrint('record_dose_event RPC failed (${e.code}): ${e.message}');
            }
          } catch (e) {
            debugPrint('record_dose_event RPC error: $e');
          }

          if (rpcMissing && fallbackLegacySync != null) {
            synced = await fallbackLegacySync(taskId, action, localDate, actedAtMs, rootId);
            if (synced && action == 'taken') anyTaskUpdated = true;
          }
        } else if (fallbackLegacySync != null) {
          synced = await fallbackLegacySync(null, action, localDate, actedAtMs, rootId);
        }

        if (synced) {
          if (!isDuplicate && caregiverIds.isNotEmpty) {
            final canSend = await claimNotification(clientEventId);
            if (canSend) {
              bool sent = false;
              if (sendBatchOutcomeNotification != null) {
                sent = await sendBatchOutcomeNotification(
                  caregiverIds: caregiverIds,
                  title: title,
                  action: action,
                  alarmId: rootId,
                  snoozeCount: snoozeCount,
                  clientEventId: clientEventId,
                );
              } else if (sendOutcomeNotification != null) {
                final results = await Future.wait(
                  caregiverIds.map(
                    (cid) => sendOutcomeNotification(
                      caregiverId: cid,
                      title: title,
                      action: action,
                      alarmId: rootId,
                      snoozeCount: snoozeCount,
                      clientEventId: clientEventId,
                    ),
                  ),
                );
                sent = results.every((ok) => ok);
              }
              if (!sent) {
                await releaseNotification(clientEventId);
              }
            }
          }
          if (clientEventId.isNotEmpty) confirmedEventIds.add(clientEventId);
        }
      }

      return anyTaskUpdated;
    } catch (e) {
      debugPrint('AlarmSyncService.flushPendingDoseEvents error: $e');
      return anyTaskUpdated;
    } finally {
      if (confirmedEventIds.isNotEmpty) {
        await clearEvents(confirmedEventIds);
      }
      final confirmedSet = confirmedEventIds.toSet();
      final unconfirmed = claimedEventIds.where((id) => !confirmedSet.contains(id)).toList();
      if (unconfirmed.isNotEmpty) {
        await releaseClaims(unconfirmed);
      }
      _isFlushingOutbox = false;
      if (_pendingOutboxFlush) {
        _pendingOutboxFlush = false;
        final trailing = await flushPendingDoseEventsWithAdapters(
          userId: userId,
          claimEvents: claimEvents,
          releaseClaims: releaseClaims,
          clearEvents: clearEvents,
          claimNotification: claimNotification,
          releaseNotification: releaseNotification,
          getCaregiverId: getCaregiverId,
          getCaregiverIds: getCaregiverIds,
          sendOutcomeNotification: sendOutcomeNotification,
          sendBatchOutcomeNotification: sendBatchOutcomeNotification,
          recordEventRpc: recordEventRpc,
          fallbackLegacySync: fallbackLegacySync,
        );
        anyTaskUpdated = anyTaskUpdated || trailing;
      }
    }
  }

  static Future<bool> _notifyCaregiversOutcome({
    required List<String> caregiverIds,
    required String title,
    required String action,
    required String alarmId,
    required int snoozeCount,
    String clientEventId = '',
  }) async {
    String? type;
    String? notifTitle;
    String? notifBody;
    switch (action) {
      case 'taken':
        type = 'task_completed';
        notifTitle = 'Dose Taken';
        notifBody = 'Care receiver took: $title';
        break;
      case 'snoozed':
        type = 'alarm_snoozed';
        notifTitle = 'Dose Snoozed';
        notifBody = 'Care receiver snoozed $title (#$snoozeCount)';
        break;
      case 'missed':
        type = 'alarm_missed';
        notifTitle = 'Missed Dose Alert!';
        notifBody = 'Care receiver missed: $title';
        break;
      case 'dismissed':
        type = 'alarm_dismissed';
        notifTitle = 'Reminder Dismissed';
        notifBody = 'Care receiver dismissed $title without marking taken';
        break;
      default:
        return false;
    }
    final res = await FcmService.sendBatchNotification(
      receiverIds: caregiverIds,
      title: notifTitle,
      body: notifBody,
      type: type,
      extraData: {
        'alarm_id': alarmId,
        'action': action,
        if (clientEventId.isNotEmpty) 'client_event_id': clientEventId,
      },
    );
    return res.allDelivered;
  }

  /// Checks native Android alarm permissions/volume and reports to Supabase
  /// `device_alarm_health` so caregivers can see degraded phones.
  static Future<AlarmReadiness?> checkAndReportAlarmReadiness({
    required SupabaseClient supabase,
    required String userId,
  }) async {
    final readiness = await NativeAlarmService.getAlarmReadiness();
    if (readiness == null) return null;
    latestReadiness.value = readiness;

    try {
      await supabase.from('device_alarm_health').upsert(
        {
          'user_id': userId,
          'exact_alarm_granted': readiness.exactAlarmGranted,
          'full_screen_granted': readiness.fullScreenGranted,
          'notifications_granted': readiness.notificationsGranted,
          'battery_opt_exempt': readiness.batteryOptExempt,
          'alarm_stream_volume': readiness.alarmStreamVolume,
          'dnd_bypass_enabled': readiness.dndBypassGranted,
          'last_synced_at': DateTime.now().toUtc().toIso8601String(),
        },
        onConflict: 'user_id',
      );
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST205' && e.code != '42P01') {
        debugPrint('device_alarm_health upsert error (${e.code}): ${e.message}');
      }
    } catch (e) {
      debugPrint('device_alarm_health upsert failed: $e');
    }

    return readiness;
  }
}
