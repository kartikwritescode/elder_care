import 'dart:async';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/utils/battery_utils.dart';
import '../controllers/caregiver_dashboard_controller.dart';

class StatusSection extends StatefulWidget {
  const StatusSection({super.key});

  @override
  State<StatusSection> createState() => _StatusSectionState();
}

class _StatusSectionState extends State<StatusSection>
    with WidgetsBindingObserver {
  CaregiverDashboardController get controller => Get.find<CaregiverDashboardController>();
  final now = DateTime.now().obs;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      now.value = DateTime.now();
      _startTicker();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _stopTicker();
    }
  }

  void _startTicker() {
    if (_ticker != null && _ticker!.isActive) return;
    // update "Xm ago" every minute while visible
    _ticker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) {
        now.value = DateTime.now();
      }
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopTicker();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final mood = controller.receiverMood.value;
      final hasMood = controller.moodAvailable.value;

      final battery = controller.battery.value;
      final charging = controller.isCharging.value;
      final connected = controller.fitbitConnected.value;
      final batteryStale = controller.isBatteryStale.value;
      final batteryAge = controller.batteryAgeText.value;
      final locStale = controller.isLocationStale.value;
      final locOutdated = controller.isLocationOutdated.value;

      final syncing = controller.isRefreshing.value;
      final lastSync = controller.lastLocationUpdate.value;
      final syncBorderColor = locOutdated
          ? Colors.red.shade400
          : locStale
              ? Colors.amber.shade600
              : Colors.blue.shade300;
      final syncTextColor = locOutdated
          ? Colors.red.shade800
          : locStale
              ? Colors.amber.shade900
              : Colors.blueGrey;
      final syncBgColor = locOutdated
          ? Colors.red.shade50
          : locStale
              ? Colors.amber.shade50
              : Colors.white;

      return Padding(
        padding: EdgeInsets.symmetric(horizontal: Get.width * 0.05),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFFF6F8F7),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Mood
              Expanded(
                child: Row(
                  children: [
                    Text(
                      _emojiOnlyForMood(mood, hasMood),
                      style: const TextStyle(fontSize: 18),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _labelForMood(mood, hasMood),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.manrope(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 10),

              // Wearable
              _statusChip(
                icon: connected ? Icons.watch : Icons.watch_off,
                bg: connected ? Colors.teal.shade50 : Colors.red.shade50,
                iconColor:
                connected ? Colors.teal.shade700 : Colors.red.shade700,
              ),

              const SizedBox(width: 8),

              // Battery status (muted amber when reading is >30m old so stale % isn't shown as live)
              Semantics(
                label: charging
                    ? "Receiver battery $battery percent, charging${batteryStale && batteryAge.isNotEmpty ? ', updated $batteryAge ago (stale)' : ''}"
                    : "Receiver battery $battery percent${batteryStale && batteryAge.isNotEmpty ? ', updated $batteryAge ago (stale)' : ''}",
                child: _statusChip(
                  icon: BatteryStyle.iconForState(
                    battery,
                    isCharging: charging,
                  ),
                  label: batteryStale && batteryAge.isNotEmpty
                      ? "$battery%?"
                      : "$battery%",
                  bg: batteryStale ? Colors.amber.shade50 : Colors.white,
                  iconColor: batteryStale
                      ? Colors.amber.shade800
                      : BatteryStyle.colorForLevel(battery),
                ),
              ),

              const SizedBox(width: 8),

              // Sync
              GestureDetector(
                onTap: syncing ? null : controller.refreshData,
                child: Container(
                  height: 32,
                  padding:
                  const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: syncBgColor,
                    borderRadius: BorderRadius.circular(20),
                    border:
                    Border.all(color: syncBorderColor),
                  ),
                  child: Row(
                    children: [
                      Text(
                        _adaptiveSyncLabel(lastSync, now.value),
                        style: GoogleFonts.manrope(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: syncTextColor,
                        ),
                      ),
                      const SizedBox(width: 6),
                      TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: syncing ? 4 : 0),
                        duration: const Duration(seconds: 1),
                        builder: (context, value, child) {
                          return Transform.rotate(
                            angle: value * 3.14,
                            child: child,
                          );
                        },
                        child: Icon(
                          Icons.sync,
                          size: 14,
                          color: syncTextColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );

    });
  }
}
String _adaptiveSyncLabel(DateTime? last, DateTime now) {
  return CaregiverDashboardController.formatCompactAge(last, now);
}
String _labelForMood(String mood, bool hasMood) {
  if (!hasMood) return "Mood not updated";

  switch (mood) {
    case "very_happy":
      return "Feeling great";
    case "happy":
      return "Feeling good";
    case "neutral":
      return "Feeling okay";
    case "sad":
      return "Feeling low";
    case "very_sad":
      return "Feeling very low";
    default:
      return "Mood unavailable";
  }
}

String _emojiOnlyForMood(String mood, bool hasMood) {
  if (!hasMood) return "😐";

  switch (mood) {
    case "very_happy":
      return "😄";
    case "happy":
      return "🙂";
    case "neutral":
      return "😐";
    case "sad":
      return "🙁";
    case "very_sad":
      return "😢";
    default:
      return "❓";
  }
}
Widget _statusChip({
  required IconData icon,
  String? label,
  Color bg = Colors.white,
  Color iconColor = Colors.black54,
}) {
  return Container(
    height: 32,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(16),
    ),
    child: Row(
      children: [
        Icon(icon, size: 16, color: iconColor),
        if (label != null) ...[
          const SizedBox(width: 4),
          Text(
            label,
            style: GoogleFonts.manrope(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: Colors.black87,
            ),
          ),
        ],
      ],
    ),
  );
}

