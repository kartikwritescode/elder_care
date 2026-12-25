import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../../../app/widgets/spinning_refresh_icon.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../../dashboard/controllers/nav_controller.dart';
import '../controllers/caregiver_dashboard_controller.dart';
import '../controllers/location_controller.dart';
import '../widgets/map_markers.dart';
import '../widgets/safe_zone_bottom_panel.dart';
import '../widgets/safe_zone_dialogs.dart';

class LocationScreen extends StatelessWidget {
  const LocationScreen({super.key});

  @override
  Widget build(BuildContext context) {
    debugPrint("🗺️ LocationScreen BUILD");

    final CaregiverDashboardController dashboard =
        Get.find<CaregiverDashboardController>();

    return Obx(() {
      final linkedUserId = dashboard.receiverId.value;

      debugPrint("🗺️ linkedReceiverId = $linkedUserId");

      // Receiver not linked yet
      if (linkedUserId.isEmpty) {
        return const Scaffold(
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 60, color: Colors.grey),
                  SizedBox(height: 16),
                  Text(
                    "No receiver linked yet.",
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 18),
                  ),
                ],
              ),
            ),
          ),
        );
      }

      // receiver IS linked → get or create controller
      final controller = Get.isRegistered<LocationController>(tag: linkedUserId)
          ? Get.find<LocationController>(tag: linkedUserId)
          : Get.put(
              LocationController(linkedUserId: linkedUserId),
              tag: linkedUserId,
            );

      return _buildLocationMapUI(context, controller);
    });
  }

  void _handleUseReceiverLocation(
    BuildContext context,
    LocationController controller,
  ) {
    final check = controller.checkReceiverLocationForSafeZone();

    switch (check) {
      case ReceiverLocationCheckResult.unavailable:
        controller.showStatusMessage(
          'Location Unavailable',
          'We haven\'t received the receiver\'s location yet. Tap refresh and try again.',
          isWarning: true,
        );
        return;
      case ReceiverLocationCheckResult.invalid:
        controller.showStatusMessage(
          'Invalid Coordinates',
          'The receiver\'s current location isn\'t valid yet. Please wait for a fresh update.',
          isWarning: true,
        );
        return;
      case ReceiverLocationCheckResult.outdated:
        final ageText = controller.timeAgo.value.isNotEmpty
            ? ' (${controller.timeAgo.value})'
            : '';
        controller.showStatusMessage(
          'Location May Be Outdated',
          'The receiver\'s last update is too old$ageText. Refresh their location before setting a Safe Zone.',
          isWarning: true,
        );
        return;
      case ReceiverLocationCheckResult.valid:
        showSafeZoneConfirmationSheet(
          context: context,
          controller: controller,
          center: controller.receiverLocation.value!,
          fromReceiverLocation: true,
        );
    }
  }

  Widget _buildLocationMapUI(
    BuildContext context,
    LocationController controller,
  ) {
    final rawInset = MediaQuery.of(context).viewPadding.bottom;
    final bottomInset = rawInset > 24 ? rawInset : 0.0;
    final navBarHeight = Get.height * 0.11 + bottomInset;
    final topInset = MediaQuery.paddingOf(context).top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
      ),
      child: Scaffold(
      extendBodyBehindAppBar: true,
      body: Stack(
        children: [
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFFeaf4f2), Color(0xFFfdfaf6)],
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
              ),
            ),
          ),

          // LIFECYCLE-AWARE MAP WITH MEMOIZED MARKERS & CIRCLES ============
          _MemoizedLocationMap(
            controller: controller,
            onTap: (pos) {
              showSafeZoneConfirmationSheet(
                context: context,
                controller: controller,
                center: pos,
                fromReceiverLocation: false,
              );
            },
          ),

          // Subtle top safe-area scrim so map labels don't collide with status bar icons.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: topInset + 12,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      const Color(0xFFeaf4f2).withValues(alpha: 0.94),
                      const Color(0xFFeaf4f2).withValues(alpha: 0.0),
                    ],
                    stops: const [0.6, 1.0],
                  ),
                ),
              ),
            ),
          ),

          // FLOATING APPBAR (PRESERVED AS-IS)
          Positioned(
            top: 40,
            left: 16,
            right: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                color: Colors.white.withValues(alpha: 0.75),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 10,
                    offset: Offset(0, 4),
                  )
                ],
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // BACK BUTTON
                  GestureDetector(
                    onTap: () => Get.back(),
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0xFF7AB7A7).withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.all(6),
                      child: const Icon(Icons.arrow_back,
                          color: Color(0xFF7AB7A7)),
                    ),
                  ),

                  const SizedBox(width: 8),

                  // Tappable title + refresh button so tapping the app bar refreshes
                  // and rotates the loader cleanly.
                  Expanded(
                    child: Obx(() {
                      final refreshing = controller.isRefreshingLocation.value;
                      return Semantics(
                        button: true,
                        enabled: !refreshing,
                        label: refreshing
                            ? 'Refreshing receiver location'
                            : 'Receiver location. Tap to refresh',
                        excludeSemantics: true,
                        onTap: refreshing
                            ? null
                            : () => controller.fetchLocation(isRefresh: true),
                        child: Material(
                          color: Colors.transparent,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: refreshing
                                ? null
                                : () => controller.fetchLocation(isRefresh: true),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    "Receiver’s Location",
                                    textAlign: TextAlign.center,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.nunito(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.black87,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF7AB7A7).withValues(
                                      alpha: refreshing ? 0.32 : 0.2,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  padding: const EdgeInsets.all(6),
                                  child: SpinningRefreshIcon(
                                    isSpinning: refreshing,
                                    icon: Icons.refresh,
                                    size: 24,
                                    color: const Color(0xFF7AB7A7),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    }),
                  ),
                ],
              ),
            ),
          ),

          // ADAPTIVE SAFE ZONE BOTTOM PANEL ==============================
          Positioned(
            bottom: navBarHeight + 12,
            left: 16,
            right: 16,
            child: SafeZoneBottomPanel(
              controller: controller,
              onUseReceiverLocation: () =>
                  _handleUseReceiverLocation(context, controller),
              onRemoveSafeZone: () => showRemoveSafeZoneDialog(
                context: context,
                controller: controller,
              ),
              onDirections: () => controller.openDirectionsToReceiver(),
            ),
          ),
        ],
      ),
    ),
    );
  }
}

/// Renders the dedicated Location screen GoogleMap only while Location tab (2)
/// owns the active map surface, and memoizes marker & circle collections so
/// unrelated reactive changes never trigger redundant map allocations.
class _MemoizedLocationMap extends StatefulWidget {
  final LocationController controller;
  final void Function(LatLng) onTap;

  const _MemoizedLocationMap({
    required this.controller,
    required this.onTap,
  });

  @override
  State<_MemoizedLocationMap> createState() => _MemoizedLocationMapState();
}

class _MemoizedLocationMapState extends State<_MemoizedLocationMap> {
  Object? _lastMarkersKey;
  Set<Marker> _cachedMarkers = const {};

  Object? _lastCirclesKey;
  Set<Circle> _cachedCircles = const {};

  bool _hasEverBeenActive = false;

  Set<Marker> _resolveMarkers({
    required LatLng? receiver,
    required LatLng? safeCenter,
    required bool geofenceActive,
    required LatLng? pendingCenter,
    required bool isOutside,
    required bool isOutdated,
    required bool markersReady,
  }) {
    final key = Object.hash(
      receiver?.latitude,
      receiver?.longitude,
      safeCenter?.latitude,
      safeCenter?.longitude,
      geofenceActive,
      pendingCenter?.latitude,
      pendingCenter?.longitude,
      isOutside,
      isOutdated,
      markersReady,
    );

    if (_lastMarkersKey == key) return _cachedMarkers;
    _lastMarkersKey = key;

    final set = <Marker>{};
    if (safeCenter != null && geofenceActive) {
      set.add(
        Marker(
          markerId: const MarkerId("safe_center"),
          position: safeCenter,
          icon: ElderCareMapMarkers.safeZoneCenter,
          anchor: const Offset(0.5, 0.5),
          zIndexInt: 1,
        ),
      );
    }

    if (pendingCenter != null) {
      set.add(
        Marker(
          markerId: const MarkerId("pending_safe_center"),
          position: pendingCenter,
          icon: ElderCareMapMarkers.pendingCenter,
          anchor: const Offset(0.5, 0.5),
          zIndexInt: 2,
        ),
      );
    }

    if (receiver != null) {
      set.add(
        Marker(
          markerId: const MarkerId("receiver"),
          position: receiver,
          alpha: isOutdated ? 0.55 : 1.0,
          icon: isOutside
              ? ElderCareMapMarkers.receiverOutside
              : ElderCareMapMarkers.receiverInside,
          anchor: const Offset(0.5, 0.92),
          zIndexInt: 3,
        ),
      );
    }

    _cachedMarkers = set;
    return _cachedMarkers;
  }

  Set<Circle> _resolveCircles({
    required LatLng? safeCenter,
    required int safeRadius,
    required bool geofenceActive,
    required bool isOutside,
    required LatLng? pendingCenter,
    required int pendingRadius,
  }) {
    final key = Object.hash(
      safeCenter?.latitude,
      safeCenter?.longitude,
      safeRadius,
      geofenceActive,
      isOutside,
      pendingCenter?.latitude,
      pendingCenter?.longitude,
      pendingRadius,
    );

    if (_lastCirclesKey == key) return _cachedCircles;
    _lastCirclesKey = key;

    final set = <Circle>{};
    if (safeCenter != null && geofenceActive) {
      final strokeColor = isOutside
          ? const Color(0xFFD97706).withValues(alpha: 0.85)
          : Colors.teal.withValues(alpha: 0.7);
      final fillColor = isOutside
          ? const Color(0xFFF59E0B).withValues(alpha: 0.16)
          : Colors.teal.withValues(alpha: 0.18);

      set.add(
        Circle(
          circleId: const CircleId("safe_zone"),
          center: safeCenter,
          radius: safeRadius.toDouble(),
          strokeWidth: 2,
          strokeColor: strokeColor,
          fillColor: fillColor,
        ),
      );
    }

    if (pendingCenter != null) {
      set.add(
        Circle(
          circleId: const CircleId("pending_safe_zone"),
          center: pendingCenter,
          radius: pendingRadius.toDouble(),
          strokeWidth: 2,
          strokeColor: const Color(0xFF2B6F60).withValues(alpha: 0.8),
          fillColor: const Color(0xFF7AB7A7).withValues(alpha: 0.22),
        ),
      );
    }

    _cachedCircles = set;
    return _cachedCircles;
  }

  @override
  void dispose() {
    widget.controller.onMapDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final nav = Get.isRegistered<NavController>()
        ? Get.find<NavController>()
        : null;

    return Obx(() {
      final isActive = nav == null || nav.activeMapTab.value == 2;
      if (isActive && !_hasEverBeenActive) {
        _hasEverBeenActive = true;
      }

      if (!_hasEverBeenActive) {
        return const SizedBox.expand();
      }

      final receiver = c.receiverLocation.value;
      if (c.isLoading.value && receiver == null) {
        return const Center(child: ShieldSilkDrawLoader(size: 76));
      }

      final safeCenter = c.safeCenter.value;
      final safeRadius = c.safeRadius.value;
      final geofenceActive = c.geofenceActive.value;
      final pendingCenter = c.pendingCenter.value;
      final pendingRadius = c.pendingRadius.value;
      final isOutside = c.safeZoneStatus.value == SafeZoneStatus.outside;
      final isOutdated = c.locationFreshness.value == LocationFreshness.outdated;
      final markersReady = c.customMarkersReady.value;

      final markers = _resolveMarkers(
        receiver: receiver,
        safeCenter: safeCenter,
        geofenceActive: geofenceActive,
        pendingCenter: pendingCenter,
        isOutside: isOutside,
        isOutdated: isOutdated,
        markersReady: markersReady,
      );

      final circles = _resolveCircles(
        safeCenter: safeCenter,
        safeRadius: safeRadius,
        geofenceActive: geofenceActive,
        isOutside: isOutside,
        pendingCenter: pendingCenter,
        pendingRadius: pendingRadius,
      );

      final initial = receiver ?? const LatLng(20.5937, 78.9629);

      // Keep the native GoogleMap alive via Offstage so tab switches never
      // destroy/recreate the platform map surface.
      return Offstage(
        offstage: !isActive,
        child: IgnorePointer(
          ignoring: !isActive,
          child: GoogleMap(
            key: const ValueKey('caregiver_location_map'),
            initialCameraPosition: CameraPosition(
              target: initial,
              zoom: 15,
            ),
            onMapCreated: c.onMapCreated,
            zoomControlsEnabled: false,
            myLocationButtonEnabled: false,
            zoomGesturesEnabled: true,
            scrollGesturesEnabled: true,
            rotateGesturesEnabled: true,
            tiltGesturesEnabled: true,
            markers: markers,
            circles: circles,
            onTap: widget.onTap,
          ),
        ),
      );
    });
  }
}
