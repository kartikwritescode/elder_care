import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:intl/intl.dart';
import '../../../core/models/task_model.dart';
import '../../../core/services/alarm_sync_service.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../events/views/eventssection.dart';
import '../../tasks/controllers/task_controller.dart';
import '../../tasks/views/task_section.dart';
import '../controllers/carereceiver_dashboard_controller.dart';
import '../controllers/schedule_controller.dart';
import '../widgets/context_strip.dart';
import '../widgets/mood_dialog.dart';
import '../widgets/reciever_status_chip.dart';
import 'receiver_notifications_screen.dart';

class ReceiverDashboardScreen extends StatefulWidget {
  const ReceiverDashboardScreen({super.key});

  /// Counts pending tasks scheduled for [day] using the exact same visibility
  /// and completion rules as the Schedule tab.
  static int countPendingTasksForDay(List<TaskModel> tasks, DateTime day) {
    final startOfDay = DateTime(day.year, day.month, day.day);
    final dayKey = DateFormat('yyyy-MM-dd').format(startOfDay);
    return tasks
        .where(
          (t) =>
              ScheduleController.shouldAppearOnDay(t, startOfDay) &&
              !t.isCompletedOnDate(dayKey),
        )
        .length;
  }

  @override
  State<ReceiverDashboardScreen> createState() => _ReceiverDashboardScreenState();
}

class _ReceiverDashboardScreenState extends State<ReceiverDashboardScreen> {
  final ReceiverDashboardController controller = Get.isRegistered<ReceiverDashboardController>()
      ? Get.find<ReceiverDashboardController>()
      : Get.put(ReceiverDashboardController(), permanent: true);
  final EventsController eventsController = Get.find<EventsController>();
  bool _dialogShown = false;
  Worker? _moodWorker;

  @override
  void initState() {
    super.initState();

    if (controller.shouldShowMoodDialog.value && !_dialogShown) {
      _scheduleMoodDialog();
    }

    _moodWorker = ever(controller.shouldShowMoodDialog, (bool show) {
      if (show && !_dialogShown && !controller.isSubmittingMood.value && mounted) {
        _scheduleMoodDialog();
      } else if (!show) {
        _dialogShown = false;
      }
    });
  }

  void _scheduleMoodDialog() {
    _dialogShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && Get.isDialogOpen != true) {
        MoodDialog.show(context);
      }
    });
  }

  List<ContextStripItem> _buildRealContextItems() {
    final items = <ContextStripItem>[];
    final now = DateTime.now();

    final upcomingEvents = eventsController.events
        .where((e) => e.eventTime.toLocal().isAfter(now))
        .toList()
      ..sort((a, b) => a.eventTime.compareTo(b.eventTime));

    if (upcomingEvents.isNotEmpty) {
      final nextEvent = upcomingEvents.first;
      final local = nextEvent.eventTime.toLocal();
      final hour12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
      final minute = local.minute.toString().padLeft(2, '0');
      final period = local.hour >= 12 ? 'PM' : 'AM';
      items.add(
        ContextStripItem(
          icon: Icons.event,
          title: "Upcoming",
          subtitle: "${nextEvent.title} at $hour12:$minute $period",
          color: Colors.teal,
        ),
      );
    }

    if (Get.isRegistered<TaskController>()) {
      final pendingTasks = ReceiverDashboardScreen.countPendingTasksForDay(
        Get.find<TaskController>().tasks,
        now,
      );
      if (pendingTasks > 0) {
        items.add(
          ContextStripItem(
            icon: Icons.medication,
            title: "Today's Tasks",
            subtitle:
                "$pendingTasks pending ${pendingTasks == 1 ? 'reminder' : 'reminders'} scheduled",
            color: Colors.orange,
          ),
        );
      }
    }

    if (items.isEmpty) {
      items.add(
        ContextStripItem(
          icon: Icons.check_circle,
          title: "All set",
          subtitle: "No upcoming alerts right now",
          color: Colors.green,
        ),
      );
    }

    return items;
  }

  @override
  void dispose() {
    _moodWorker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {

    // WidgetsBinding.instance.addPostFrameCallback((_) {
    //   if (!controller.isLoading.value &&
    //       controller.shouldShowMoodDialog.value &&
    //       !_dialogShown) {
    //     _dialogShown = true;
    //     showMoodDialog(context);
    //   }
    // });



    final h = Get.height;
    final w = Get.width;
    final rawBottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final bottomNavInset = rawBottomInset > 24 ? rawBottomInset : 0.0;
    // Keep every task row (and its right-side checkmark) scrollable above both
    // the floating bottom nav bar and the SOS FAB without moving the FAB.
    final bottomScrollPadding = (h * 0.11) + bottomNavInset + 96.0;

    return Scaffold(
      backgroundColor: Colors.white,
      body: RefreshIndicator(
        onRefresh: ()=>controller.refreshDashboard(),
        child: Container(
          height: h,
          width: w,
          decoration: const BoxDecoration(
            image: DecorationImage(
              image: AssetImage("assets/auth/login_bg.png"),
              fit: BoxFit.cover,
              opacity: 0.05,
            ),
            gradient: LinearGradient(
              colors: [Color(0xFFeaf4f2), Color(0xFFfdfaf6)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
          child: Obx(
                () => controller.isLoading.value
                ? const Center(child: ShieldSilkDrawLoader(size: 76))
                : SingleChildScrollView(
              padding: EdgeInsets.only(
                // horizontal: w * 0.01,
                top: h * 0.04,
                bottom: bottomScrollPadding,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  /// GREETING
                  SizedBox(height: h * 0.01),
                  ReceiverHeaderSection(w,h),


                  SizedBox(height: h * 0.001),

                  /// DEVICE STATUS
                  ReceiverStatusChips(),

                  /// VISIBLE SHARING INDICATOR + PAUSE/RESUME CONTROL (REL-09)
                  Obx(() {
                    final consented = controller.hasTrackingConsent.value;
                    final paused = controller.isSharingPaused.value;
                    final sharing =
                        controller.isSharingLocation.value && !paused && consented;
                    final Color bgColor = sharing
                        ? const Color(0xFFECF5F2)
                        : const Color(0xFFF2F6F5);
                    final Color borderColor = sharing
                        ? const Color(0xFFC2DDD4)
                        : const Color(0xFFD9E6E2);
                    final Color fgColor = sharing
                        ? const Color(0xFF2F5D58)
                        : const Color(0xFF4F625E);
                    final String label = !consented
                        ? "Sharing off (consent needed)"
                        : (paused
                            ? "Location sharing paused"
                            : "Sharing location with caregiver");
                    final String btnText = !consented
                        ? "Review"
                        : (paused ? "Resume" : "Pause");

                    return Padding(
                      padding: EdgeInsets.fromLTRB(w * 0.05, 10, w * 0.05, 0),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: bgColor,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: borderColor),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                sharing
                                    ? Icons.location_on_rounded
                                    : Icons.location_off_rounded,
                                size: 17,
                                color: fgColor,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                label,
                                style: GoogleFonts.nunito(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: fgColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            _bannerActionButton(
                              label: btnText,
                              fgColor: fgColor,
                              borderColor: borderColor,
                              onPressed: () => controller.togglePauseSharing(),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),

                  /// ACTIONABLE LOCATION ISSUE BANNER
                  Obx(() {
                    if (!controller.hasLocationIssue.value) {
                      return const SizedBox.shrink();
                    }
                    return Semantics(
                      liveRegion: true,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(w * 0.05, 8, w * 0.05, 0),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFBF4E9),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: const Color(0xFFE8CFA8)),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.8),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(
                                  Icons.warning_amber_rounded,
                                  size: 18,
                                  color: Color(0xFF9A5B13),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  controller.locationStatusMessage.value,
                                  style: GoogleFonts.nunito(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: const Color(0xFF7C4F16),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              _bannerActionButton(
                                label: "Fix",
                                fgColor: const Color(0xFF7C4F16),
                                borderColor: const Color(0xFFE2CFAF),
                                onPressed: () =>
                                    controller.openLocationPermissionSettings(),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }),

                  /// OPTIONAL HEALTH CONNECT / STEP TRACKING STATUS BAR
                  Obx(() {
                    if (!controller.hasHealthConnectIssue.value) {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: EdgeInsets.fromLTRB(w * 0.05, 8, w * 0.05, 0),
                      child: Material(
                        color: const Color(0xFFF3F7F6),
                        borderRadius: BorderRadius.circular(16),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => controller.openHealthConnectPermissions(),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border:
                                  Border.all(color: const Color(0xFFD9E6E2)),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 32,
                                  height: 32,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFE6F3EF),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: const Icon(
                                    Icons.directions_walk_rounded,
                                    size: 18,
                                    color: Color(0xFF2F5D58),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        controller
                                            .healthConnectStatusMessage.value,
                                        style: GoogleFonts.nunito(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w800,
                                          color: const Color(0xFF2F5D58),
                                        ),
                                      ),
                                      Text(
                                        controller.healthConnectSubtitle.value,
                                        style: GoogleFonts.nunito(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: const Color(0xFF637470),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _bannerActionButton(
                                  label:
                                      controller.healthConnectActionLabel.value,
                                  fgColor: const Color(0xFF2F5D58),
                                  borderColor: const Color(0xFFC5D9D3),
                                  onPressed: () =>
                                      controller.openHealthConnectPermissions(),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),

                  SizedBox(height: h * 0.01),

                  // Alarm readiness alert banner (only visible if phone cannot reliably ring)
                  Obx(() {
                    final r = AlarmSyncService.latestReadiness.value;
                    if (r == null || r.isHealthy) return const SizedBox.shrink();
                    return _buildAlarmReadinessBanner(r);
                  }),

                  // Real dynamic items derived from actual events & tasks (no hardcoded alerts)
                  Obx(() => ContextStrip(items: _buildRealContextItems())),


                  /// EVENTS
                  EventSection(),

                  SizedBox(height: h * 0.03),

                  /// TASKS
                  TaskSection(
                    receiverIdOverride: controller.supabase.auth.currentUser?.id,
                  ),

                  // SizedBox(height: h * 0.045),

                  /// SOS
                  // sosButton(w, h),

                  // SizedBox(height: h * 0.04),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _bannerActionButton({
    required String label,
    required Color fgColor,
    required Color borderColor,
    required VoidCallback onPressed,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onPressed,
        child: Container(
          constraints: const BoxConstraints(minHeight: 34),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: borderColor),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: GoogleFonts.nunito(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: fgColor,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAlarmReadinessBanner(AlarmReadiness r) {
    const fgColor = Color(0xFF8A5A1A);
    const borderColor = Color(0xFFE2CFAF);
    final actions = <Widget>[];

    void addAction(String label, VoidCallback onPressed) {
      actions.add(
        _bannerActionButton(
          label: label,
          fgColor: fgColor,
          borderColor: borderColor,
          onPressed: onPressed,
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
      margin: EdgeInsets.fromLTRB(Get.width * 0.05, 8, Get.width * 0.05, 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFFBF4E9),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE8CFA8)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.notifications_active_outlined,
                  size: 18,
                  color: fgColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Alarms may not ring reliably',
                  style: GoogleFonts.nunito(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: fgColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            r.issues.join(' • '),
            style: GoogleFonts.nunito(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: const Color(0xFF6B5B45),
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

  Widget ReceiverHeaderSection(double w , double h){
    return Padding(
      padding:  EdgeInsets.symmetric(horizontal: w*0.05),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  controller.greeting,
                  style: GoogleFonts.nunito(
                    fontSize: w * 0.045,
                    color: Colors.black54,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Notifications',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ReceiverNotificationsScreen(),
                    ),
                  );
                },
                icon: const Icon(CupertinoIcons.bell),
              )
            ],
          ),
          Text(
            controller.userName.value,
            style: GoogleFonts.nunito(
              fontSize: w * 0.065,
              fontWeight: FontWeight.w800,
              color: Colors.black87,
            ),
          ),
        ],
      ),
    );
  }
}
