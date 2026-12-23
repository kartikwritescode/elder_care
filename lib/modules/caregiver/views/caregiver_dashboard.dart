
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/app_cached_image.dart';
import '../../../app/widgets/eldercare_loaders.dart';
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

  Worker? _receiverWorker;

  @override
  void initState() {
    super.initState();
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

  @override
  void dispose() {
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
    return Scaffold(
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

        return SingleChildScrollView(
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
                              Obx(() => Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      SizedBox(height: srch * 0.01),
                                      Text(
                                        controller.name.value,
                                        style: GoogleFonts.nunito(
                                          fontSize: 28,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.black87,
                                        ),
                                      ),
                                      SizedBox(height: srch * 0.0001),
                                      Text(
                                        "Location refreshed ${controller.lastLocationRefresh.value}",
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
                                    ],
                                  )),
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
        );
        }),
      );
    }




  }



