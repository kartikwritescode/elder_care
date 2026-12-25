import 'dart:async';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/services/consent_service.dart';
import '../../../core/services/location_service.dart';
import 'carereceiver_dashboard_controller.dart';

class ReceiverLocationController extends GetxController {
  final LocationService _locationService = LocationService();

  Timer? _locationTimer;
  final RxBool permissionGranted = false.obs;

  @override
  void onInit() {
    super.onInit();
    _initLocationFlow();
  }

  Future<void> _initLocationFlow() async {
    if (_isDashboardHandlingLocation()) {
      _locationTimer?.cancel();
      _locationTimer = null;
      return;
    }

    final ok = await _locationService.requestPermissions();
    permissionGranted.value = ok;

    if (!ok) return;

    // 🔁 Start periodic updates
    _startTracking();
  }

  bool _isDashboardHandlingLocation() {
    if (Get.isRegistered<ReceiverDashboardController>()) {
      final dashboard = Get.find<ReceiverDashboardController>();
      return !dashboard.isClosed;
    }
    return false;
  }

  void cancelTrackingIfDashboardActive() {
    if (_isDashboardHandlingLocation()) {
      _locationTimer?.cancel();
      _locationTimer = null;
    }
  }

  bool _hasConsentToShare() {
    try {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid == null || uid.isEmpty) return false;
      return ConsentService.hasActiveTrackingConsent(uid) &&
          !ConsentService.isSharingPaused(uid);
    } catch (_) {
      return false;
    }
  }

  void _startTracking() {
    if (_isDashboardHandlingLocation()) {
      // ReceiverDashboardController already manages location updates with geofencing
      _locationTimer?.cancel();
      _locationTimer = null;
      return;
    }
    if (!_hasConsentToShare()) {
      _locationTimer?.cancel();
      _locationTimer = null;
      return;
    }
    // update immediately once
    _locationService.updateLocationInSupabase();

    // then every 2 minutes
    _locationTimer = Timer.periodic(
      const Duration(minutes: 2),
      (timer) {
        if (_isDashboardHandlingLocation() || !_hasConsentToShare()) {
          timer.cancel();
          _locationTimer = null;
          return;
        }
        _locationService.updateLocationInSupabase();
      },
    );
  }

  @override
  void onClose() {
    _locationTimer?.cancel();
    super.onClose();
  }
}
