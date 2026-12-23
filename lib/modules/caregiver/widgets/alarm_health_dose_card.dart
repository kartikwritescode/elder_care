import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/models/task_model.dart';
import '../../../core/services/notification_service.dart';
import '../../tasks/controllers/task_controller.dart';

/// Pure summary counts for Today's Dose Summary card.
class TodayDoseCounts {
  final int taken;
  final int snoozed;
  final int missed;
  final int pending;

  const TodayDoseCounts({
    required this.taken,
    required this.snoozed,
    required this.missed,
    required this.pending,
  });
}

/// Compact caregiver dashboard card displaying:
///  1. Today's Dose Outcomes (`taken`, `snoozed`, `missed`, `pending`) from `dose_logs`
///     combined with today's remaining scheduled alarm-enabled tasks from `TaskController`.
///  2. Receiver Phone Alarm Health warning if exact alarms, full-screen alerts,
///     notifications, battery optimization, or alarm volume are degraded.
class AlarmHealthDoseCard extends StatefulWidget {
  final String receiverId;
  const AlarmHealthDoseCard({super.key, required this.receiverId});

  static const List<String> _weekdayKeys = [
    'mon',
    'tue',
    'wed',
    'thu',
    'fri',
    'sat',
    'sun',
  ];

  /// Returns whether [task] has a scheduled occurrence on local calendar day [day].
  static bool isTaskScheduledForDate(TaskModel task, DateTime day) {
    if (!task.alarmEnabled || task.deletedAt != null) return false;
    final targetDay = DateTime(day.year, day.month, day.day);
    final repeat = task.repeatType.toLowerCase().trim();

    DateTime? startDay;
    if (task.datetime != null && task.datetime!.isNotEmpty) {
      final parsed = DateTime.tryParse(task.datetime!)?.toLocal();
      if (parsed != null) {
        startDay = DateTime(parsed.year, parsed.month, parsed.day);
      }
    }

    switch (repeat) {
      case 'none':
        return startDay != null && startDay == targetDay;
      case 'tomorrow':
        if (startDay == null) return false;
        final day2 = DateTime(startDay.year, startDay.month, startDay.day + 1);
        return targetDay == startDay || targetDay == day2;
      case 'daily':
        return startDay == null || !targetDay.isBefore(startDay);
      case 'weekly':
        if (startDay == null) return false;
        return !targetDay.isBefore(startDay) && startDay.weekday == targetDay.weekday;
      case 'custom':
        if (startDay != null && targetDay.isBefore(startDay)) return false;
        final todayKey = _weekdayKeys[targetDay.weekday - 1];
        return task.repeatDays
            .map((d) => d.toLowerCase().trim())
            .contains(todayKey);
      default:
        return false;
    }
  }

  /// Combines today's `dose_logs` rows with unacted alarm-enabled tasks scheduled
  /// for today so newly added reminders immediately appear in `Pending` without
  /// double-counting tasks that already have a `dose_logs` entry today.
  static TodayDoseCounts computeTodayDoseCounts({
    required List<Map<String, dynamic>> doseLogRows,
    required List<TaskModel> tasks,
    required String receiverId,
    required DateTime now,
    required bool usedDoseLogs,
  }) {
    final todayKey = DateFormat('yyyy-MM-dd').format(now);
    int taken = 0;
    int snoozed = 0;
    int missed = 0;
    int pending = 0;
    final loggedTaskIds = <int>{};

    if (usedDoseLogs) {
      for (final raw in doseLogRows) {
        final rawTaskId = raw['task_id'];
        final tid = rawTaskId is int
            ? rawTaskId
            : (rawTaskId is num
                ? rawTaskId.toInt()
                : int.tryParse(rawTaskId?.toString() ?? ''));
        if (tid != null) loggedTaskIds.add(tid);

        final status = (raw['status'] ?? '').toString().toLowerCase().trim();
        if (status == 'taken') {
          taken++;
        } else if (status == 'snoozed') {
          snoozed++;
        } else if (status == 'missed' || status == 'dismissed') {
          missed++;
        } else if (status != 'skipped') {
          pending++;
        }
      }
    }

    for (final t in tasks) {
      if (receiverId.isNotEmpty && t.receiverId != receiverId) continue;
      if (!t.alarmEnabled || t.deletedAt != null) continue;
      if (usedDoseLogs && t.id != null && loggedTaskIds.contains(t.id!)) {
        continue;
      }
      if (!isTaskScheduledForDate(t, now)) continue;
      if (t.isCompletedOnDate(todayKey)) {
        taken++;
      } else {
        pending++;
      }
    }

    return TodayDoseCounts(
      taken: taken,
      snoozed: snoozed,
      missed: missed,
      pending: pending,
    );
  }

  @override
  State<AlarmHealthDoseCard> createState() => _AlarmHealthDoseCardState();
}

class _AlarmHealthDoseCardState extends State<AlarmHealthDoseCard>
    with WidgetsBindingObserver {
  final SupabaseClient _supabase = Supabase.instance.client;
  bool _loading = false;
  bool _refreshQueued = false;
  int _taken = 0;
  int _snoozed = 0;
  int _missed = 0;
  int _pending = 0;
  List<String> _healthIssues = const [];
  String? _loadedForReceiverId;
  Worker? _tasksWorker;
  Worker? _notifWorker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _attachWorkers();
    _loadSummary();
  }

  void _attachWorkers() {
    if (_tasksWorker == null && Get.isRegistered<TaskController>()) {
      _tasksWorker = ever(Get.find<TaskController>().tasks, (_) {
        _requestRefresh();
      });
    }
    _notifWorker ??= ever(NotificationService.doseSummaryRefreshTick, (_) {
      _requestRefresh();
    });
  }

  void _requestRefresh() {
    if (!mounted) return;
    if (_loading) {
      _refreshQueued = true;
      return;
    }
    _loadSummary();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _attachWorkers();
      _requestRefresh();
    }
  }

  @override
  void didUpdateWidget(covariant AlarmHealthDoseCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _attachWorkers();
    if (oldWidget.receiverId != widget.receiverId) {
      _loadSummary();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tasksWorker?.dispose();
    _notifWorker?.dispose();
    super.dispose();
  }

  Future<void> _loadSummary() async {
    final rid = widget.receiverId;
    if (rid.isEmpty) return;
    if (_loading && _loadedForReceiverId == rid) {
      _refreshQueued = true;
      return;
    }
    _loadedForReceiverId = rid;
    _refreshQueued = false;
    setState(() => _loading = true);

    final now = DateTime.now();
    final todayKey = DateFormat('yyyy-MM-dd').format(now);
    List<Map<String, dynamic>> doseLogRows = const [];
    bool usedDoseLogs = false;

    try {
      final rows = await _supabase
          .from('dose_logs')
          .select('task_id, status')
          .eq('receiver_id', rid)
          .eq('local_date', todayKey);

      doseLogRows = (rows as List)
          .whereType<Map>()
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
      usedDoseLogs = true;
    } catch (_) {
      // Table not deployed yet — gracefully fall back to TaskController state.
    }

    final tasks = Get.isRegistered<TaskController>()
        ? List<TaskModel>.from(Get.find<TaskController>().tasks)
        : const <TaskModel>[];

    final counts = AlarmHealthDoseCard.computeTodayDoseCounts(
      doseLogRows: doseLogRows,
      tasks: tasks,
      receiverId: rid,
      now: now,
      usedDoseLogs: usedDoseLogs,
    );

    final issues = <String>[];
    try {
      final health = await _supabase
          .from('device_alarm_health')
          .select()
          .eq('user_id', rid)
          .maybeSingle();
      if (health != null) {
        if (health['notifications_granted'] == false) issues.add('Notifications off');
        if (health['exact_alarm_granted'] == false) issues.add('Exact alarm denied');
        if (health['full_screen_granted'] == false) issues.add('Full-screen blocked');
        if (health['battery_opt_exempt'] == false) issues.add('Battery saver active');
        final vol = (health['alarm_stream_volume'] as num?)?.toInt() ?? 1;
        if (vol <= 0) issues.add('Alarm volume muted');
      }
    } catch (_) {}

    if (!mounted) return;
    setState(() {
      _taken = counts.taken;
      _snoozed = counts.snoozed;
      _missed = counts.missed;
      _pending = counts.pending;
      _healthIssues = issues;
      _loading = false;
    });

    if (_refreshQueued) {
      _refreshQueued = false;
      _loadSummary();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF3F6F7),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: _missed > 0 || _healthIssues.isNotEmpty
              ? const Color(0xFFFFB74D)
              : const Color(0xFFE1E6E8),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.medication_outlined, size: 20, color: Color(0xFF7AB7A7)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  "Today's Dose Summary",
                  style: GoogleFonts.nunito(fontSize: 15, fontWeight: FontWeight.w800),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: _loading
                    ? const ShieldSilkDrawLoader(size: 20)
                    : const Icon(Icons.refresh, size: 18),
                onPressed: _loading ? null : _loadSummary,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _statChip('Taken', _taken, const Color(0xFF2E7D32)),
              _statChip('Snoozed', _snoozed, const Color(0xFFEF6C00)),
              _statChip('Missed', _missed, const Color(0xFFC62828)),
              _statChip('Pending', _pending, Colors.blueGrey),
            ],
          ),
          if (_healthIssues.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF3E0),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.phone_android, size: 16, color: Color(0xFFE65100)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Receiver phone: ${_healthIssues.join(' • ')}',
                      style: GoogleFonts.nunito(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFFE65100),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statChip(String label, int count, Color color) {
    return Column(
      children: [
        Text(
          count.toString(),
          style: GoogleFonts.nunito(
            fontSize: 18,
            fontWeight: FontWeight.w900,
            color: color,
          ),
        ),
        Text(
          label,
          style: GoogleFonts.nunito(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: Colors.black54,
          ),
        ),
      ],
    );
  }
}
