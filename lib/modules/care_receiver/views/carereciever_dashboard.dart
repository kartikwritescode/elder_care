import 'package:elder_care/modules/events/controllers/events_controller.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../events/views/eventssection.dart';
import '../../tasks/controllers/task_controller.dart';
import '../../tasks/views/task_section.dart';
import '../controllers/carereceiver_dashboard_controller.dart';
import '../widgets/context_strip.dart';
import '../widgets/mood_dialog.dart';
import '../widgets/reciever_status_chip.dart';

class ReceiverDashboardScreen extends StatefulWidget {
  const ReceiverDashboardScreen({super.key});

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
      if (show && !_dialogShown && mounted) {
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
      final pendingTasks = Get.find<TaskController>()
          .tasks
          .where((t) => !t.isCompleted)
          .length;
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
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
              padding: EdgeInsets.only(
                // horizontal: w * 0.01,
                top: h * 0.04,
                bottom: kBottomNavigationBarHeight*0.2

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


                  SizedBox(height: h * 0.01),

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
              Text(
                controller.greeting,
                style: GoogleFonts.nunito(
                  fontSize: w * 0.045,
                  color: Colors.black54,
                  fontWeight: FontWeight.w600,
                ),
              ),
              IconButton(onPressed: (){
                //todo implement notif screen
              }, icon:Icon(CupertinoIcons.bell))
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
