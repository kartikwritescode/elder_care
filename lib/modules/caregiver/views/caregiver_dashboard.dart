
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/app_cached_image.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../../../app/widgets/spinning_refresh_icon.dart';
import '../../../core/services/native_alarm_service.dart';
import '../../dashboard/controllers/nav_controller.dart';
import '../../events/views/eventssection.dart';
import '../../tasks/controllers/task_controller.dart';
import '../widgets/alarm_health_dose_card.dart';
import '../widgets/caregiver_map.dart';
import '../widgets/healthstatussection.dart';
import '../../tasks/views/task_section.dart';
import '../controllers/caregiver_dashboard_controller.dart';
import '../widgets/statussection.dart';

class CaregiverDashboard extends StatefulWidget {
  const CaregiverDashboard({super.key});

  @override
  State<CaregiverDashboard> createState() => _CaregiverDashboardState();
}

class _CaregiverDashboardState extends State<CaregiverDashboard> {
  final controller = Get.find<CaregiverDashboardController>();
  final TaskController taskController = Get.find<TaskController>();
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _isScrolled = ValueNotifier<bool>(false);

  Worker? _receiverWorker;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    debugPrint("🖥️ CaregiverDashboard initState");
    debugPrint("🖥️ receiverId at init: ${controller.receiverId.value}");

    // 1️⃣ If receiverId is ALREADY available
    final rid = controller.receiverId.value;
    if (rid.isNotEmpty) {
      taskController.loadTasksForReceiver(rid);
    }

    // 2️⃣ If receiverId comes LATER
    _receiverWorker = ever<String?>(controller.receiverId, (rid) {
      debugPrint("🖥️ Dashboard saw receiverId change → $rid");

      if (rid == null || rid.isEmpty) return;

      if (taskController.currentReceiverId != rid) {
        taskController.loadTasksForReceiver(rid);
      }
    });
  }

  void _onScroll() {
    final scrolled = _scrollController.hasClients && _scrollController.offset > 12;
    if (scrolled != _isScrolled.value) {
      _isScrolled.value = scrolled;
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _isScrolled.dispose();
    _receiverWorker?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    debugPrint("🖥️ CaregiverDashboard BUILD");
    debugPrint("🖥️ receiverId=${controller.receiverId.value}");
    debugPrint("🖥️ isMapReady=${controller.isMapReady.value}");

    final srch = Get.height;
    final srcw = Get.width;
    final topInset = MediaQuery.paddingOf(context).top;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: Scaffold(
      backgroundColor: Colors.white,
      body: Obx(() {
        if (controller.receiverId.value.isEmpty) {
          if (!controller.isLoading.value) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.person_off_outlined, size: 60, color: Colors.grey),
                    const SizedBox(height: 16),
                    Text(
                      "No care receiver linked yet.",
                      textAlign: TextAlign.center,
                      style: GoogleFonts.nunito(fontSize: 18, color: Colors.black54),
                    ),
                  ],
                ),
              ),
            );
          }
          return const Center(
            child: ShieldSilkDrawLoader(size: 76),
          );
        }

        if (!controller.isMapReady.value) {
          return const Center(child: ShieldSilkDrawLoader(size: 76));
        }

        final nav = Get.isRegistered<NavController>()
            ? Get.find<NavController>()
            : null;

        return Stack(
          children: [
            SingleChildScrollView(
              controller: _scrollController,
              padding: EdgeInsets.only(
                bottom: kBottomNavigationBarHeight * 0.2,
              ),
              child: Column(
            children: [
              // =================== MAP + PANEL STACK ===================
              Stack(
                clipBehavior: Clip.none,
                children: [
                  // MAP — tightly scoped Obx so vitals/mood/steps never rebuild it
                  SizedBox(
                    height: Get.height * 0.42,
                    width: double.infinity,
                    child: Obx(() => CaregiverMap(
                          lat: controller.lat.value,
                          lng: controller.lng.value,
                          isActive: nav == null || nav.activeMapTab.value == 0,
                          onMapCreated: controller.onMapCreated,
                          onMapDisposed: controller.onMapDisposed,
                        )),
                  ),

                  // WHITE PANEL
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: Container(
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(40),
                          topRight: Radius.circular(40),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // title and location
                          Row(
                            children: [
                              SizedBox(width: srcw * 0.35),
                              Expanded(
                                child: Obx(() => Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        SizedBox(height: srch * 0.01),
                                        Text(
                                          controller.name.value,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: GoogleFonts.nunito(
                                            fontSize: 28,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.black87,
                                          ),
                                        ),
                                        SizedBox(height: srch * 0.0001),
                                        GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: controller.isRefreshing.value
                                              ? null
                                              : () => controller.refreshData(
                                                    showFeedback: true,
                                                  ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Flexible(
                                                child: Text(
                                                  controller.lastLocationRefresh.value,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: GoogleFonts.nunito(
                                                    fontSize: 14,
                                                    fontWeight: controller.isLocationStale.value
                                                        ? FontWeight.w700
                                                        : FontWeight.normal,
                                                    color: controller.isLocationOutdated.value
                                                        ? const Color(0xFFB91C1C)
                                                        : controller.isLocationStale.value
                                                            ? const Color(0xFFB45309)
                                                            : Colors.grey[600],
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 4),
                                              SpinningRefreshIcon(
                                                isSpinning: controller.isRefreshing.value,
                                                icon: Icons.refresh_rounded,
                                                size: 14,
                                                color: controller.isLocationOutdated.value
                                                    ? const Color(0xFFB91C1C)
                                                    : controller.isLocationStale.value
                                                        ? const Color(0xFFB45309)
                                                        : const Color(0xFF7AB7A7),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    )),
                              ),
                              SizedBox(width: srcw * 0.04),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),

                  // PROFILE PICTURE inside the white panel
                  Positioned(
                    bottom: srch * 0.03,
                    left: srcw * .08,
                    child: Obx(() => Container(
                          width: 85,
                          height: 85,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: Colors.white, width: 4),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(16),
                            child: controller.profileUrl.value.isEmpty
                                ? Image.asset("assets/images/def_png.png",
                                    fit: BoxFit.cover)
                                : AppCachedImage(
                                    imageUrl: controller.profileUrl.value,
                                    fit: BoxFit.cover,
                                    width: 85,
                                    height: 85,
                                    memCacheWidth: 200,
                                    memCacheHeight: 200,
                                    errorWidget: Image.asset(
                                      "assets/images/def_png.png",
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                          ),
                        )),
                  ),
                ],
              ),

              SizedBox(height: srch * 0.01),
              // Receiver switcher (shown only when 2+ care receivers are linked).
              Obx(() {
                final receivers = controller.linkedReceivers;
                if (receivers.length <= 1) return const SizedBox.shrink();
                return SizedBox(
                  height: 44,
                  child: ListView.separated(
                    padding: EdgeInsets.symmetric(horizontal: srcw * 0.05),
                    scrollDirection: Axis.horizontal,
                    itemCount: receivers.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (_, i) {
                      final r = receivers[i];
                      final selected = controller.receiverId.value == r.id;
                      return ChoiceChip(
                        label: Text(
                          r.fullName?.trim().isNotEmpty == true
                              ? r.fullName!.trim()
                              : 'Receiver ${i + 1}',
                        ),
                        selected: selected,
                        selectedColor: const Color(0xFF7AB7A7),
                        labelStyle: TextStyle(
                          color: selected ? Colors.white : Colors.black87,
                          fontWeight: FontWeight.w600,
                        ),
                        onSelected: (_) => controller.switchReceiver(r.id),
                      );
                    },
                  ),
                );
              }),
              // Notification permission warning banner (zero layout space when granted).
              Obx(() {
                if (controller.notificationsGranted.value) {
                  return const SizedBox.shrink();
                }
                return const CaregiverNotificationsDisabledBanner();
              }),
              SizedBox(height: srch * 0.006),
              StatusSection(),
              SizedBox(height: srch * 0.01),
              healthStatusSection(),
              SizedBox(height: srch * 0.015),
              Obx(() => AlarmHealthDoseCard(receiverId: controller.receiverId.value)),
              SizedBox(height: srch * 0.015),
              EventSection(),
              SizedBox(height: srch * 0.02),
              TaskSection(),
            ],
          ),
        ),
            // Subtle top safe-area scrim when scrolled so cards don't bleed under status bar icons.
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topInset + 10,
              child: IgnorePointer(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _isScrolled,
                  builder: (_, scrolled, __) => AnimatedOpacity(
                    opacity: scrolled ? 1.0 : 0.72,
                    duration: const Duration(milliseconds: 180),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.white.withValues(alpha: 0.94),
                            Colors.white.withValues(alpha: 0.0),
                          ],
                          stops: const [0.65, 1.0],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
        }),
      ),
    );
    }




  }

/// Compact warning banner shown on Caregiver Home only while POST_NOTIFICATIONS
/// is disabled. Matches the existing alarm-readiness banner palette and typography.
class CaregiverNotificationsDisabledBanner extends StatelessWidget {
  final VoidCallback? onEnable;

  const CaregiverNotificationsDisabledBanner({super.key, this.onEnable});

  @override
  Widget build(BuildContext context) {
    const fgColor = Color(0xFF8A5A1A);
    const borderColor = Color(0xFFE2CFAF);
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 6, 20, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
              Icons.notifications_off_outlined,
              size: 18,
              color: fgColor,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Notifications are off',
                  style: GoogleFonts.nunito(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: fgColor,
                  ),
                ),
                Text(
                  'SOS and care alerts will not appear.',
                  style: GoogleFonts.nunito(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF6B5B45),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: Colors.white.withValues(alpha: 0.85),
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: onEnable ?? NativeAlarmService.openNotificationSettings,
              child: Container(
                constraints: const BoxConstraints(minHeight: 34),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: borderColor),
                ),
                alignment: Alignment.center,
                child: Text(
                  'Enable',
                  style: GoogleFonts.nunito(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: fgColor,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}



