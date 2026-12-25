import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../core/models/event_model.dart';
import '../../../core/repositories/event_repository.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../../core/services/fcm_service.dart';

class SupabaseEventService {
  static EventRepository get _repo => Get.isRegistered<EventRepository>()
      ? Get.find<EventRepository>()
      : EventRepository();

  static Future<List<EventModel>> fetchEvents(
    String receiverId, {
    void Function(List<EventModel>)? onCacheLoaded,
  }) async {
    return await _repo.getEvents(receiverId, onCacheLoaded: onCacheLoaded);
  }

  static Future<EventModel?> createEvent(EventModel event) async {
    return await _repo.createEvent(event);
  }

  static Future<EventModel?> updateEvent(EventModel event) async {
    return await _repo.updateEvent(event);
  }

  static Future<bool> deleteEvent(int id, {String? receiverId}) async {
    if (receiverId != null) {
      return await _repo.deleteEvent(id, receiverId);
    } else {
      try {
        await Supabase.instance.client.from('events').delete().eq('id', id);
        return true;
      } catch (_) {
        return false;
      }
    }
  }
}

class EventsController extends GetxController {
  SupabaseClient get supabase => Supabase.instance.client;
  final RxList<EventModel> events = <EventModel>[].obs;
  String? currentReceiverId;

  final isLoading = false.obs;
  final titleController = TextEditingController();
  final dateController = TextEditingController();
  final notesController = TextEditingController();
  final category = 'Medication'.obs;

  final List<String> categories = [
    'Medication',
    'Appointment',
    'Vitals',
    'Activity',
    'Reminder',
    'Other',
    'General',
  ];

  int? editingId;
  DateTime? pickedDate;
  TimeOfDay? pickedTime;
  int _loadGeneration = 0;
  bool _isSavingEvent = false;
  EventModel? _lastDeletedEvent;
  static const int maxTitleLength = 200;
  static const int maxNotesLength = 1000;

  @override
  void onClose() {
    titleController.dispose();
    dateController.dispose();
    notesController.dispose();
    super.onClose();
  }

  /// Resets all user-scoped state (invoked on logout since EventsController is permanent).
  void resetState() {
    _loadGeneration++;
    events.clear();
    clearForm();
    currentReceiverId = null;
    isLoading.value = false;
  }

  void clearForm() {
    titleController.clear();
    dateController.clear();
    notesController.clear();
    category.value = 'Medication';
    editingId = null;
    pickedDate = null;
    pickedTime = null;
  }

  Future<void> loadEventsForReceiver(String receiverId) async {
    final gen = ++_loadGeneration;
    currentReceiverId = receiverId;
    try {
      final list = await SupabaseEventService.fetchEvents(
        receiverId,
        onCacheLoaded: (cachedList) {
          if (gen == _loadGeneration && !isClosed) {
            events.assignAll(cachedList);
          }
        },
      );
      if (gen != _loadGeneration || isClosed) return;
      events.assignAll(list);
    } catch (e) {
      debugPrint('fetchEvents error: $e');
    }
  }

  DateTime? _combinedDateTime() {
    if (pickedDate == null && pickedTime == null) return null;
    final d = pickedDate ?? DateTime.now();
    final t = pickedTime ?? const TimeOfDay(hour: 9, minute: 0);
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  Future<bool> addEvent() async {
    if (_isSavingEvent) return false;
    final trimmedTitle = titleController.text.trim();
    if (trimmedTitle.isEmpty) {
      AppSnackbar.show('Validation', 'Enter event title');
      return false;
    }
    if (trimmedTitle.length > maxTitleLength) {
      AppSnackbar.show('Validation', 'Event title must be $maxTitleLength characters or fewer');
      return false;
    }
    final trimmedNotes = notesController.text.trim();
    if (trimmedNotes.length > maxNotesLength) {
      AppSnackbar.show('Validation', 'Notes must be $maxNotesLength characters or fewer');
      return false;
    }
    final dt = _combinedDateTime();
    if (dt == null || dt.isBefore(DateTime.now())) {
      AppSnackbar.show('Validation', 'Select future date & time');
      return false;
    }
    if (currentReceiverId == null) return false;

    _isSavingEvent = true;
    try {
      final model = EventModel(
        receiverId: currentReceiverId!,
        title: trimmedTitle,
        eventTime: dt,
        category: category.value,
        notes: trimmedNotes,
      );

      final created = await SupabaseEventService.createEvent(model);
      if (created != null) {
        events.add(created);
        events.sort((a, b) => a.eventTime.compareTo(b.eventTime));

        // Native Alarm Scheduling (forward notes as instructions)
        final notes = created.notes.trim().isNotEmpty ? created.notes.trim() : null;
        final isReceiver = supabase.auth.currentUser?.id == currentReceiverId;
        final updatedAtMs = DateTime.now().millisecondsSinceEpoch;
        if (isReceiver) {
          await NativeAlarmService.schedule(
            alarmId: "event_${created.id}",
            dateTime: created.eventTime,
            title: created.title,
            instructions: notes,
            localHour: created.eventTime.hour,
            localMinute: created.eventTime.minute,
            updatedAtMs: updatedAtMs,
          );
        } else {
          final res = await FcmService.sendRemoteAlarm(
            receiverId: currentReceiverId!,
            alarmId: "event_${created.id}",
            time: created.eventTime,
            title: created.title,
            instructions: notes,
            localHour: created.eventTime.hour,
            localMinute: created.eventTime.minute,
            updatedAtMs: updatedAtMs,
          );
          if (res.isFailure) {
            AppSnackbar.show(
              'Saved Locally',
              "Event saved — receiver's phone will sync when online.",
              snackPosition: SnackPosition.BOTTOM,
            );
            await FcmService.sendScheduleSync(
              receiverId: currentReceiverId!,
              taskId: 'event_${created.id}',
              minVersion: updatedAtMs,
            );
          }
        }

        // Notify ALL linked caregivers if receiver added an event
        if (isReceiver) {
          final caregivers = await _getCaregiverIds();
          for (final cgId in caregivers) {
            await FcmService.sendNotification(
              receiverId: cgId,
              title: "New Event Added",
              body: "Receiver added: ${created.title}",
              type: "event_added",
            );
          }
        }

        clearForm();
        AppSnackbar.show('Success', 'Event added');
        return true;
      }

      AppSnackbar.show(
        'Error',
        'Could not add event. Please check your connection and try again.',
        snackPosition: SnackPosition.BOTTOM,
      );
      return false;
    } catch (e) {
      debugPrint('addEvent error: $e');
      AppSnackbar.show(
        'Error',
        'Could not add event. Please check your connection and try again.',
        snackPosition: SnackPosition.BOTTOM,
      );
      return false;
    } finally {
      _isSavingEvent = false;
    }
  }

  Future<bool> confirmEdit() async {
    if (_isSavingEvent) return false;
    final receiverId = currentReceiverId;
    if (editingId == null || receiverId == null || receiverId.isEmpty) {
      return false;
    }
    final trimmedTitle = titleController.text.trim();
    if (trimmedTitle.isEmpty) {
      AppSnackbar.show('Validation', 'Enter event title');
      return false;
    }
    if (trimmedTitle.length > maxTitleLength) {
      AppSnackbar.show('Validation', 'Event title must be $maxTitleLength characters or fewer');
      return false;
    }
    final trimmedNotes = notesController.text.trim();
    if (trimmedNotes.length > maxNotesLength) {
      AppSnackbar.show('Validation', 'Notes must be $maxNotesLength characters or fewer');
      return false;
    }
    final dt = _combinedDateTime();
    if (dt == null || !dt.isAfter(DateTime.now())) {
      AppSnackbar.show('Validation', 'Select future date & time');
      return false;
    }

    _isSavingEvent = true;
    try {
      final model = EventModel(
        id: editingId,
        receiverId: receiverId,
        title: trimmedTitle,
        eventTime: dt,
        category: category.value,
        notes: trimmedNotes,
      );

      final updated = await SupabaseEventService.updateEvent(model);
      if (updated != null) {
        final idx = events.indexWhere((e) => e.id == updated.id);
        if (idx != -1) events[idx] = updated;
        events.sort((a, b) => a.eventTime.compareTo(b.eventTime));

        // Reschedule Native Alarm (AlarmScheduler cancels stale advance notifs automatically)
        final notes = updated.notes.trim().isNotEmpty ? updated.notes.trim() : null;
        final isReceiver = supabase.auth.currentUser?.id == receiverId;
        final updatedAtMs = DateTime.now().millisecondsSinceEpoch;
        if (isReceiver) {
          await NativeAlarmService.cancel("event_${updated.id}");
          await NativeAlarmService.schedule(
            alarmId: "event_${updated.id}",
            dateTime: updated.eventTime,
            title: updated.title,
            instructions: notes,
            localHour: updated.eventTime.hour,
            localMinute: updated.eventTime.minute,
            updatedAtMs: updatedAtMs,
          );
        } else {
          final res = await FcmService.sendRemoteAlarm(
            receiverId: receiverId,
            alarmId: "event_${updated.id}",
            time: updated.eventTime,
            title: updated.title,
            instructions: notes,
            localHour: updated.eventTime.hour,
            localMinute: updated.eventTime.minute,
            updatedAtMs: updatedAtMs,
          );
          if (res.isFailure) {
            AppSnackbar.show(
              'Saved Locally',
              "Event updated — receiver's phone will sync when online.",
              snackPosition: SnackPosition.BOTTOM,
            );
          }
        }

        clearForm();
        return true;
      }

      AppSnackbar.show(
        'Error',
        'Could not update event. Please check your connection and try again.',
        snackPosition: SnackPosition.BOTTOM,
      );
      return false;
    } catch (e) {
      debugPrint('confirmEdit event error: $e');
      AppSnackbar.show(
        'Error',
        'Could not update event. Please check your connection and try again.',
        snackPosition: SnackPosition.BOTTOM,
      );
      return false;
    } finally {
      _isSavingEvent = false;
    }
  }

  Future<void> deleteEventConfirmed(int id) async {
    final receiverId = currentReceiverId;
    if (receiverId == null || receiverId.isEmpty) return;
    try {
      final existing = events.firstWhereOrNull((e) => e.id == id);
      final deleted = await SupabaseEventService.deleteEvent(
        id,
        receiverId: receiverId,
      );
      if (!deleted) {
        AppSnackbar.show(
          'Delete Failed',
          'Could not delete event. Please check your connection.',
          snackPosition: SnackPosition.BOTTOM,
        );
        return;
      }

      _lastDeletedEvent = existing;
      events.removeWhere((e) => e.id == id);
      final myUid = supabase.auth.currentUser?.id;
      final isReceiver = myUid == receiverId;

      if (isReceiver) {
        await NativeAlarmService.cancel("event_$id");
        final caregivers = await _getCaregiverIds();
        for (final cgId in caregivers) {
          await FcmService.sendNotification(
            receiverId: cgId,
            title: "Event Deleted",
            body: "Receiver deleted an event",
            type: "event_deleted",
          );
        }
      } else {
        final res = await FcmService.sendRemoteAlarm(
          receiverId: receiverId,
          alarmId: "event_$id",
          time: DateTime.now(),
          title: "",
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
          isCancel: true,
        );
        if (res.isFailure) {
          AppSnackbar.show(
            'Deleted Locally',
            "Event removed — receiver's phone will sync when online.",
            snackPosition: SnackPosition.BOTTOM,
          );
        }
      }

      AppSnackbar.show(
        'Deleted',
        existing?.title ?? 'Event removed',
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 4),
        action: _lastDeletedEvent != null
            ? SnackBarAction(
                label: 'UNDO',
                textColor: Colors.tealAccent.shade100,
                onPressed: undoDeleteEvent,
              )
            : null,
      );
    } catch (e) {
      debugPrint('deleteEventConfirmed error: $e');
      AppSnackbar.show(
        'Delete Failed',
        'Could not delete event. Please check your connection.',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  /// Restores the last deleted event when the user taps UNDO.
  Future<void> undoDeleteEvent() async {
    final deleted = _lastDeletedEvent;
    _lastDeletedEvent = null;
    if (deleted == null) return;
    try {
      final recreated = await SupabaseEventService.createEvent(
        EventModel(
          receiverId: deleted.receiverId,
          title: deleted.title,
          eventTime: deleted.eventTime,
          category: deleted.category,
          notes: deleted.notes,
        ),
      );
      if (recreated != null) {
        events.add(recreated);
        events.sort((a, b) => a.eventTime.compareTo(b.eventTime));
      } else {
        AppSnackbar.show('Undo Failed', 'Could not restore event.');
      }
    } catch (e) {
      debugPrint('undoDeleteEvent error: $e');
      AppSnackbar.show('Undo Failed', 'Could not restore event.');
    }
  }

  /// Returns all linked caregiver IDs (avoids `.maybeSingle()` PGRST116 crash on 2+ caregivers).
  Future<List<String>> _getCaregiverIds() async {
    final uid = supabase.auth.currentUser?.id;
    if (uid == null) return const [];
    try {
      final res = await supabase
          .from('care_links')
          .select('caregiver_id')
          .eq('receiver_id', uid)
          .timeout(const Duration(seconds: 10));
      return res
          .map((row) => row['caregiver_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
    } catch (e) {
      debugPrint('EventsController._getCaregiverIds error: $e');
      return const [];
    }
  }

  void startEdit(EventModel event) {
    editingId = event.id;
    titleController.text = event.title;
    notesController.text = event.notes;
    category.value = categories.contains(event.category.trim()) ? event.category.trim() : categories.first;
    final dt = event.eventTime.toLocal();
    pickedDate = DateTime(dt.year, dt.month, dt.day);
    pickedTime = TimeOfDay(hour: dt.hour, minute: dt.minute);
  }
}
