import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../tasks/controllers/task_controller.dart';

/// Compact caregiver dashboard card displaying:
///  1. Today's Dose Outcomes (`taken`, `snoozed`, `missed`, `pending`) from `dose_logs`
///     (with automatic fallback to `tasks.completed_dates` while migration is pending).
///  2. Receiver Phone Alarm Health warning if exact alarms, full-screen alerts,
///     notifications, battery optimization, or alarm volume are degraded.
class AlarmHealthDoseCard extends StatefulWidget {
  final String receiverId;
  const AlarmHealthDoseCard({super.key, required this.receiverId});

  @override
  State<AlarmHealthDoseCard> createState() => _AlarmHealthDoseCardState();
}

class _AlarmHealthDoseCardState extends State<AlarmHealthDoseCard> {
  final SupabaseClient _supabase = Supabase.instance.client;
  bool _loading = false;
  int _taken = 0;
  int _snoozed = 0;
  int _missed = 0;
  int _pending = 0;
  List<String> _healthIssues = const [];
  String? _loadedForReceiverId;

  @override
  void initState() {
    super.initState();
    _loadSummary();
  }

  @override
  void didUpdateWidget(covariant AlarmHealthDoseCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.receiverId != widget.receiverId) {
      _loadSummary();
    }
  }

  Future<void> _loadSummary() async {
    final rid = widget.receiverId;
    if (rid.isEmpty || (_loading && _loadedForReceiverId == rid)) return;
    _loadedForReceiverId = rid;
    setState(() => _loading = true);

    final todayKey = DateFormat('yyyy-MM-dd').format(DateTime.now());
    int taken = 0;
    int snoozed = 0;
    int missed = 0;
    int pending = 0;
    bool usedDoseLogs = false;

    try {
      final rows = await _supabase
          .from('dose_logs')
          .select('status')
          .eq('receiver_id', rid)
          .eq('local_date', todayKey);

      for (final raw in (rows as List)) {
        final status = (raw['status'] ?? '').toString();
        if (status == 'taken') {
          taken++;
        } else if (status == 'snoozed') {
          snoozed++;
        } else if (status == 'missed' || status == 'dismissed') {
          missed++;
        } else {
          pending++;
        }
      }
      usedDoseLogs = true;
    } catch (_) {
      // Table not deployed yet — gracefully fall back to TaskController state.
    }

    if (!usedDoseLogs && Get.isRegistered<TaskController>()) {
      final tasks = Get.find<TaskController>().tasks;
      for (final t in tasks) {
        if (!t.alarmEnabled) continue;
        if (t.isCompletedOnDate(todayKey)) {
          taken++;
        } else {
          pending++;
        }
      }
    }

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
      _taken = taken;
      _snoozed = snoozed;
      _missed = missed;
      _pending = pending;
      _healthIssues = issues;
      _loading = false;
    });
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
