import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/models/event_model.dart';
import '../../../core/models/task_model.dart';
import '../../../core/services/alarm_sync_service.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../events/controllers/events_controller.dart';
import '../../tasks/controllers/task_controller.dart';

/// Lightweight model for recent dose/care updates read from `dose_logs` under RLS.
@immutable
class CareDoseUpdate {
  final String id;
  final String title;
  final String? dosage;
  final String status;
  final DateTime timestamp;
  final int snoozeCount;

  const CareDoseUpdate({
    required this.id,
    required this.title,
    this.dosage,
    required this.status,
    required this.timestamp,
    this.snoozeCount = 0,
  });

  factory CareDoseUpdate.fromMap(Map<String, dynamic> map) {
    final rawTs = map['acted_at'] ?? map['last_event_at'] ?? map['scheduled_for'];
    final parsedTs = rawTs != null
        ? (DateTime.tryParse(rawTs.toString())?.toLocal() ?? DateTime.now())
        : DateTime.now();
    final rawDosage = map['dosage_snapshot']?.toString().trim();
    return CareDoseUpdate(
      id: (map['id'] ?? '').toString(),
      title: (map['title_snapshot'] ?? 'Medication').toString(),
      dosage: (rawDosage == null || rawDosage.isEmpty || rawDosage == 'null')
          ? null
          : rawDosage,
      status: (map['status'] ?? '').toString().toLowerCase(),
      timestamp: parsedTs,
      snoozeCount: (map['snooze_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Resolved reminder entry for today's notifications view.
@immutable
class TodayReminderItem {
  final TaskModel task;
  final DateTime scheduledAt;
  final bool isOverdue;

  const TodayReminderItem({
    required this.task,
    required this.scheduledAt,
    required this.isOverdue,
  });
}

/// In-app Notifications & Activity screen for Care Receivers.
/// Surfaces only real data already in the app (alarm readiness warnings,
/// today's overdue & upcoming reminders, upcoming events, and recent
/// Supabase `dose_logs` updates when accessible under existing RLS).
class ReceiverNotificationsScreen extends StatefulWidget {
  final DateTime? nowOverride;
  final Future<List<CareDoseUpdate>> Function()? doseUpdatesLoader;

  const ReceiverNotificationsScreen({
    super.key,
    this.nowOverride,
    this.doseUpdatesLoader,
  });

  static const Set<String> _weekdays = {
    'mon',
    'tue',
    'wed',
    'thu',
    'fri',
    'sat',
    'sun',
  };

  static String _weekdayKey(int weekday) =>
      const ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'][weekday - 1];

  /// Computes [task]'s scheduled local [DateTime] for [now]'s calendar day if
  /// it applies today and has not yet been completed today. Returns `null` if
  /// the task is deleted, completed today, or not scheduled today.
  static DateTime? resolveTodayTaskTime(TaskModel task, DateTime now) {
    if (task.deletedAt != null) return null;
    final todayKey = DateFormat('yyyy-MM-dd').format(now);
    if (task.isCompletedOnDate(todayKey)) return null;
    if (task.repeatType == 'none' && task.isCompleted) return null;
    if (task.datetime == null || task.datetime!.isEmpty) return null;

    DateTime base;
    try {
      base = DateTime.parse(task.datetime!).toLocal();
    } catch (_) {
      return null;
    }

    final startDay = DateTime(base.year, base.month, base.day);
    final today = DateTime(now.year, now.month, now.day);
    if (today.isBefore(startDay)) return null;

    final repeat = task.repeatType.toLowerCase().trim();
    bool appliesToday = false;
    switch (repeat) {
      case 'none':
        appliesToday = today == startDay;
        break;
      case 'tomorrow':
        final diff = today.difference(startDay).inDays;
        appliesToday = diff == 0 || diff == 1;
        break;
      case 'daily':
        appliesToday = true;
        break;
      case 'weekly':
        appliesToday = base.weekday == now.weekday;
        break;
      case 'custom':
        final allowed = task.repeatDays
            .map((d) => d.toLowerCase().trim())
            .where((d) => _weekdays.contains(d))
            .toSet();
        appliesToday = allowed.contains(_weekdayKey(now.weekday));
        break;
      default:
        appliesToday = today == startDay;
    }

    if (!appliesToday) return null;

    int hour = base.hour;
    int minute = base.minute;
    if (task.localTime != null && task.localTime!.isNotEmpty) {
      final parts = task.localTime!.split(':');
      final parsedH = parts.isNotEmpty ? int.tryParse(parts[0]) : null;
      final parsedM = parts.length > 1 ? int.tryParse(parts[1]) : null;
      if (parsedH != null && parsedM != null) {
        hour = parsedH.clamp(0, 23);
        minute = parsedM.clamp(0, 59);
      }
    }

    return DateTime(now.year, now.month, now.day, hour, minute);
  }

  /// Splits [tasks] into today's overdue and upcoming reminder items.
  static ({List<TodayReminderItem> overdue, List<TodayReminderItem> upcoming})
      partitionTodayReminders(List<TaskModel> tasks, DateTime now) {
    final overdue = <TodayReminderItem>[];
    final upcoming = <TodayReminderItem>[];

    for (final task in tasks) {
      final dt = resolveTodayTaskTime(task, now);
      if (dt == null) continue;
      if (dt.isBefore(now)) {
        overdue.add(TodayReminderItem(task: task, scheduledAt: dt, isOverdue: true));
      } else {
        upcoming.add(TodayReminderItem(task: task, scheduledAt: dt, isOverdue: false));
      }
    }

    overdue.sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
    upcoming.sort((a, b) => a.scheduledAt.compareTo(b.scheduledAt));
    return (overdue: overdue, upcoming: upcoming);
  }

  /// Returns upcoming events starting from the beginning of [now]'s day.
  static List<EventModel> filterUpcomingEvents(
    List<EventModel> events,
    DateTime now, {
    int limit = 10,
  }) {
    final startOfToday = DateTime(now.year, now.month, now.day);
    final upcoming = events
        .where((e) => !e.eventTime.toLocal().isBefore(startOfToday))
        .toList()
      ..sort((a, b) => a.eventTime.compareTo(b.eventTime));
    if (upcoming.length > limit) {
      return upcoming.sublist(0, limit);
    }
    return upcoming;
  }

  @override
  State<ReceiverNotificationsScreen> createState() =>
      _ReceiverNotificationsScreenState();
}

class _ReceiverNotificationsScreenState
    extends State<ReceiverNotificationsScreen> {
  static const Color _kTeal = Color(0xFF7AB7A7);
  static const Color _kTealDark = Color(0xFF2F5D58);
  static const Color _kAmberFg = Color(0xFF8A5A1A);
  static const Color _kAmberBg = Color(0xFFFBF4E9);
  static const Color _kAmberBorder = Color(0xFFE8CFA8);
  static const Color _kCardBorder = Color(0xFFE0ECE9);

  List<CareDoseUpdate> _doseUpdates = const [];
  bool _loadingUpdates = false;

  @override
  void initState() {
    super.initState();
    _loadUpdates();
  }

  Future<void> _loadUpdates() async {
    if (!mounted) return;
    setState(() => _loadingUpdates = true);
    try {
      final loader = widget.doseUpdatesLoader ?? _fetchDoseUpdatesFromSupabase;
      final updates = await loader();
      if (!mounted) return;
      setState(() => _doseUpdates = updates);
    } catch (_) {
      if (!mounted) return;
      setState(() => _doseUpdates = const []);
    } finally {
      if (mounted) {
        setState(() => _loadingUpdates = false);
      }
    }
  }

  Future<List<CareDoseUpdate>> _fetchDoseUpdatesFromSupabase() async {
    try {
      final client = Supabase.instance.client;
      final userId = client.auth.currentUser?.id;
      if (userId == null || userId.isEmpty) return const [];

      final rows = await client
          .from('dose_logs')
          .select(
            'id, title_snapshot, dosage_snapshot, status, scheduled_for, acted_at, last_event_at, snooze_count',
          )
          .eq('receiver_id', userId)
          .inFilter('status', ['taken', 'snoozed', 'missed', 'dismissed'])
          .order('last_event_at', ascending: false)
          .limit(10)
          .timeout(const Duration(seconds: 8));

      return rows
          .whereType<Map<String, dynamic>>()
          .map(CareDoseUpdate.fromMap)
          .toList();
    } catch (_) {
      // Table may not be deployed yet, device may be offline, or RLS may restrict.
      return const [];
    }
  }

  Future<void> _handleRefresh() async {
    await _loadUpdates();
    try {
      final client = Supabase.instance.client;
      final userId = client.auth.currentUser?.id;
      if (userId != null && userId.isNotEmpty) {
        await Future.wait([
          if (Get.isRegistered<TaskController>())
            Get.find<TaskController>().loadTasksForReceiver(userId),
          if (Get.isRegistered<EventsController>())
            Get.find<EventsController>().loadEventsForReceiver(userId),
          AlarmSyncService.checkAndReportAlarmReadiness(
            supabase: client,
            userId: userId,
          ),
        ]);
      }
    } catch (_) {}
  }

  String _formatEventTime(DateTime dt, DateTime now) {
    final local = dt.toLocal();
    final today = DateTime(now.year, now.month, now.day);
    final eventDay = DateTime(local.year, local.month, local.day);
    final timeStr = DateFormat('h:mm a').format(local);
    if (eventDay == today) return 'Today · $timeStr';
    if (eventDay == today.add(const Duration(days: 1))) {
      return 'Tomorrow · $timeStr';
    }
    return '${DateFormat('EEE, MMM d').format(local)} · $timeStr';
  }

  String _formatUpdateTime(DateTime dt, DateTime now) {
    final diff = now.difference(dt);
    if (diff.inMinutes < 1 && !diff.isNegative) return 'Just now';
    if (diff.inMinutes < 60 && !diff.isNegative) {
      return '${diff.inMinutes}m ago';
    }
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final timeStr = DateFormat('h:mm a').format(dt);
    if (day == today) return 'Today, $timeStr';
    if (day == today.subtract(const Duration(days: 1))) {
      return 'Yesterday, $timeStr';
    }
    return '${DateFormat('MMM d').format(dt)}, $timeStr';
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.nowOverride ?? DateTime.now();

    return Scaffold(
      backgroundColor: const Color(0xFFeaf4f2),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFFeaf4f2), Color(0xFFfdfaf6)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _buildHeader(context),
              Expanded(
                child: Obx(() {
                  final readiness = AlarmSyncService.latestReadiness.value;
                  final hasReadinessIssue =
                      readiness != null && !readiness.isHealthy;

                  final allTasks = Get.isRegistered<TaskController>()
                      ? Get.find<TaskController>().tasks.toList()
                      : const <TaskModel>[];
                  final partitioned =
                      ReceiverNotificationsScreen.partitionTodayReminders(
                    allTasks,
                    now,
                  );

                  final allEvents = Get.isRegistered<EventsController>()
                      ? Get.find<EventsController>().events.toList()
                      : const <EventModel>[];
                  final upcomingEvents =
                      ReceiverNotificationsScreen.filterUpcomingEvents(
                    allEvents,
                    now,
                  );

                  final isEmpty = !hasReadinessIssue &&
                      partitioned.overdue.isEmpty &&
                      partitioned.upcoming.isEmpty &&
                      upcomingEvents.isEmpty &&
                      _doseUpdates.isEmpty;

                  return RefreshIndicator(
                    color: _kTeal,
                    onRefresh: _handleRefresh,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(18, 6, 18, 28),
                      children: [
                        if (_loadingUpdates && isEmpty)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 12),
                            child: LinearProgressIndicator(
                              minHeight: 2,
                              color: _kTeal,
                              backgroundColor: Color(0xFFD9EAE5),
                            ),
                          ),
                        if (isEmpty && !_loadingUpdates)
                          _buildEmptyState()
                        else ...[
                          if (hasReadinessIssue) ...[
                            _buildSectionLabel('Attention Needed'),
                            const SizedBox(height: 8),
                            _buildReadinessCard(readiness),
                            const SizedBox(height: 18),
                          ],
                          if (partitioned.overdue.isNotEmpty) ...[
                            _buildSectionLabel('Overdue Today'),
                            const SizedBox(height: 8),
                            ...partitioned.overdue.map(
                              (item) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _buildReminderCard(item),
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (partitioned.upcoming.isNotEmpty) ...[
                            _buildSectionLabel('Upcoming Today'),
                            const SizedBox(height: 8),
                            ...partitioned.upcoming.map(
                              (item) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _buildReminderCard(item),
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (upcomingEvents.isNotEmpty) ...[
                            _buildSectionLabel('Upcoming Events'),
                            const SizedBox(height: 8),
                            ...upcomingEvents.map(
                              (event) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _buildEventCard(event, now),
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (_doseUpdates.isNotEmpty) ...[
                            _buildSectionLabel('Recent Care Updates'),
                            const SizedBox(height: 8),
                            ..._doseUpdates.map(
                              (u) => Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _buildDoseUpdateCard(u, now),
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  );
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 18, 6),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Back',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(
              Icons.arrow_back_ios_new_rounded,
              size: 20,
              color: Colors.black87,
            ),
          ),
          const SizedBox(width: 2),
          Expanded(
            child: Text(
              'Notifications',
              style: GoogleFonts.nunito(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: Colors.black87,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionLabel(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Text(
        title,
        style: GoogleFonts.nunito(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.3,
          color: const Color(0xFF4F625E),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.only(top: 64),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 34),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: _kCardBorder),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.03),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: const Color(0xFFECF5F2),
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Icon(
                CupertinoIcons.bell_slash,
                size: 28,
                color: _kTealDark,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              "You're all caught up",
              textAlign: TextAlign.center,
              style: GoogleFonts.nunito(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: Colors.black87,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'No reminders, alerts, or recent updates right now.',
              textAlign: TextAlign.center,
              style: GoogleFonts.nunito(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Colors.black54,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReadinessCard(AlarmReadiness r) {
    final actions = <Widget>[];
    void addAction(String label, VoidCallback onPressed) {
      actions.add(
        Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: onPressed,
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFE2CFAF)),
              ),
              child: Text(
                label,
                style: GoogleFonts.nunito(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: _kAmberFg,
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (r.isAlarmMuted) {
      addAction('Unmute Alarm', NativeAlarmService.openAlarmVolumeSettings);
    }
    if (!r.exactAlarmGranted) {
      addAction('Allow Exact', NativeAlarmService.openExactAlarmSettings);
    }
    if (!r.fullScreenGranted) {
      addAction('Full-Screen', NativeAlarmService.openFullScreenIntentSettings);
    }
    if (!r.notificationsGranted) {
      addAction('Notifications', NativeAlarmService.openNotificationSettings);
    }
    if (!r.batteryOptExempt) {
      addAction('Battery Settings', NativeAlarmService.checkBatteryOptimizations);
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kAmberBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _kAmberBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.9),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.notifications_active_outlined,
                  size: 19,
                  color: _kAmberFg,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Alarms may not ring reliably',
                  style: GoogleFonts.nunito(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: _kAmberFg,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...r.issues.map(
            (issue) => Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                '• $issue',
                style: GoogleFonts.nunito(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFF6B5B45),
                ),
              ),
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ],
      ),
    );
  }

  Widget _buildReminderCard(TodayReminderItem item) {
    final isOverdue = item.isOverdue;
    final isMed = item.task.taskType == 'medicine';
    final accent = isOverdue ? _kAmberFg : _kTealDark;
    final iconBg =
        isOverdue ? const Color(0xFFFBF4E9) : const Color(0xFFECF5F2);
    final timeStr = DateFormat('h:mm a').format(item.scheduledAt);
    final subtitleParts = <String>[];
    if (item.task.dosage != null && item.task.dosage!.isNotEmpty) {
      subtitleParts.add(item.task.dosage!);
    }
    if (item.task.instructions != null && item.task.instructions!.isNotEmpty) {
      subtitleParts.add(item.task.instructions!);
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isOverdue ? _kAmberBorder : _kCardBorder,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.025),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: iconBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              isMed ? Icons.medication_rounded : Icons.alarm_rounded,
              size: 20,
              color: accent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.task.title,
                  style: GoogleFonts.nunito(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: Colors.black87,
                  ),
                ),
                if (subtitleParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    style: GoogleFonts.nunito(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.black54,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: iconBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        isOverdue ? 'Overdue · $timeStr' : 'Due at $timeStr',
                        style: GoogleFonts.nunito(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEventCard(EventModel event, DateTime now) {
    final notes = event.notes.trim();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _kCardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.025),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xFFECF5F2),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.event_rounded,
              size: 20,
              color: _kTealDark,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  event.title,
                  style: GoogleFonts.nunito(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: Colors.black87,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _formatEventTime(event.eventTime, now),
                  style: GoogleFonts.nunito(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: _kTealDark,
                  ),
                ),
                if (notes.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    notes,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.nunito(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.black54,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: const Color(0xFFF3F7F6),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              event.category,
              style: GoogleFonts.nunito(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: const Color(0xFF4F625E),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDoseUpdateCard(CareDoseUpdate update, DateTime now) {
    final (String label, Color fg, Color bg, IconData icon) =
        switch (update.status) {
      'taken' => (
          'Taken',
          const Color(0xFF236243),
          const Color(0xFFEAF6EF),
          Icons.check_circle_outline_rounded,
        ),
      'missed' => (
          'Missed',
          const Color(0xFF9E3A2B),
          const Color(0xFFFBECE9),
          Icons.error_outline_rounded,
        ),
      'snoozed' => (
          update.snoozeCount > 0
              ? 'Snoozed (${update.snoozeCount}×)'
              : 'Snoozed',
          _kAmberFg,
          _kAmberBg,
          Icons.snooze_rounded,
        ),
      _ => (
          'Dismissed',
          const Color(0xFF566562),
          const Color(0xFFF1F5F4),
          Icons.notifications_off_outlined,
        ),
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _kCardBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.025),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 19, color: fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  update.dosage != null
                      ? '${update.title} · ${update.dosage}'
                      : update.title,
                  style: GoogleFonts.nunito(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.black87,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _formatUpdateTime(update.timestamp, now),
                  style: GoogleFonts.nunito(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              label,
              style: GoogleFonts.nunito(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
