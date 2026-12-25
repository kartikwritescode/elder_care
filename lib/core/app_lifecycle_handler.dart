import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import '../modules/auth/controllers/auth_controller.dart';
import '../modules/care_receiver/controllers/activity_controller.dart';
import '../modules/care_receiver/controllers/carereceiver_dashboard_controller.dart';
import '../modules/caregiver/controllers/caregiver_dashboard_controller.dart';
import '../modules/caregiver/controllers/location_controller.dart';
import '../modules/chat/controllers/chat_controller.dart';
import '../modules/dashboard/controllers/nav_controller.dart';
import 'services/location_realtime_manager.dart';
import 'services/notification_service.dart';

enum _LifecyclePhase { unknown, foreground, background }

class AppLifecycleHandler extends WidgetsBindingObserver {
  final VoidCallback? _onResumeOverride;
  final VoidCallback? _onBackgroundOverride;
  _LifecyclePhase _lastPhase = _LifecyclePhase.unknown;

  AppLifecycleHandler({
    VoidCallback? onResume,
    VoidCallback? onBackground,
  })  : _onResumeOverride = onResume,
        _onBackgroundOverride = onBackground;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_lastPhase == _LifecyclePhase.foreground) return;
      _lastPhase = _LifecyclePhase.foreground;
      if (_onResumeOverride != null) {
        _onResumeOverride();
        return;
      }
      _handleResume();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      if (_lastPhase == _LifecyclePhase.background) return;
      _lastPhase = _LifecyclePhase.background;
      if (_onBackgroundOverride != null) {
        _onBackgroundOverride();
        return;
      }
      _handleBackground();
    }
  }

  void _handleResume() {
    if (Get.isRegistered<AuthController>()) {
      unawaited(Get.find<AuthController>().checkActiveDeviceOnResume());
    }
    unawaited(NotificationService.onAppResumed());
    ChatController.handleAppResumed();
    // Reconnect only disconnected/errored tracking broadcast channels (never tear down healthy ones).
    LocationRealtimeManager.instance.reconnectDisconnected();
    if (Get.isRegistered<CaregiverDashboardController>()) {
      final cg = Get.find<CaregiverDashboardController>();
      unawaited(cg.onAppResumed());
      final rid = cg.receiverId.value;
      final isLocationTab = Get.isRegistered<NavController>() &&
          Get.find<NavController>().selectedIndex.value == 2;
      if (isLocationTab &&
          rid.isNotEmpty &&
          Get.isRegistered<LocationController>(tag: rid)) {
        Get.find<LocationController>(tag: rid).resumePolling();
      }
    }
    if (Get.isRegistered<ReceiverDashboardController>()) {
      Get.find<ReceiverDashboardController>().onAppResumed();
    }
    if (Get.isRegistered<ActivityController>()) {
      final act = Get.find<ActivityController>();
      act.resumeWatcher();
      act.markActive();
    }
  }

  void _handleBackground() {
    ChatController.handleAppPaused();
    // Pause non-critical caregiver Realtime channels on background; FCM still
    // wakes the device for SOS, alarms, and chat messages.
    LocationRealtimeManager.instance.pauseAll();
    if (Get.isRegistered<CaregiverDashboardController>()) {
      final cg = Get.find<CaregiverDashboardController>();
      cg.pauseRealtimeChannels();
      cg.onAppBackgrounded();
      final rid = cg.receiverId.value;
      if (rid.isNotEmpty && Get.isRegistered<LocationController>(tag: rid)) {
        Get.find<LocationController>(tag: rid).pausePolling();
      }
    }
    if (Get.isRegistered<ActivityController>()) {
      final act = Get.find<ActivityController>();
      act.markActive();
      act.pauseWatcher();
    }
    if (Get.isRegistered<ReceiverDashboardController>()) {
      Get.find<ReceiverDashboardController>().onAppBackgrounded();
    }
  }
}
