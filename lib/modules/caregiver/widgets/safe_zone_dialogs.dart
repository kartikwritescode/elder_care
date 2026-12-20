import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import '../controllers/location_controller.dart';

const Color _kTeal = Color(0xFF7AB7A7);
const Color _kTealDark = Color(0xFF2B6F60);
const Color _kMintTint = Color(0xFFEDF7F4);
const Color _kSurface = Color(0xFFF6F8F7);
const Color _kDestructive = Color(0xFFDC2626);
const Color _kDestructiveTint = Color(0xFFFEF2F2);

/// Opens a polished, theme-consistent confirmation bottom sheet for creating
/// or updating a Safe Zone at [center].
///
/// Clears [LocationController.pendingCenter] if the user cancels or dismisses.
Future<void> showSafeZoneConfirmationSheet({
  required BuildContext context,
  required LocationController controller,
  required LatLng center,
  bool fromReceiverLocation = false,
}) async {
  controller.selectPendingCenter(
    center,
    fromReceiverLocation: fromReceiverLocation,
  );

  // Subtle focus on the selected area without disturbing zoom unnecessarily.
  if (controller.gmapController != null) {
    try {
      await controller.gmapController!.animateCamera(
        CameraUpdate.newLatLng(center),
      );
    } catch (_) {}
  }

  if (!context.mounted) {
    controller.clearPendingCenter();
    return;
  }

  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.22),
    transitionAnimationController: null,
    builder: (sheetContext) => _SafeZoneConfirmSheet(
      controller: controller,
      center: center,
      fromReceiverLocation: fromReceiverLocation,
    ),
  );

  if (saved != true && !controller.isClosed) {
    controller.clearPendingCenter();
  }
}

class _SafeZoneConfirmSheet extends StatelessWidget {
  final LocationController controller;
  final LatLng center;
  final bool fromReceiverLocation;

  const _SafeZoneConfirmSheet({
    required this.controller,
    required this.center,
    required this.fromReceiverLocation,
  });

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomPadding),
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          boxShadow: [
            BoxShadow(
              color: Color(0x1F000000),
              blurRadius: 24,
              offset: Offset(0, -6),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
            child: Obx(() {
              final isUpdating = controller.geofenceActive.value;
              final isSaving = controller.isSavingGeofence.value;
              final radius = controller.pendingRadius.value;
              final updatedLabel = controller.timeAgo.value;

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Drag handle
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: const Color(0xFFDDE3E1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),

                  // Header with icon badge
                  Row(
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: _kMintTint,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          fromReceiverLocation
                              ? Icons.my_location_rounded
                              : Icons.shield_outlined,
                          color: _kTealDark,
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isUpdating
                                  ? 'Update Safe Zone?'
                                  : 'Set up Safe Zone?',
                              style: GoogleFonts.nunito(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                color: const Color(0xFF1F2937),
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              fromReceiverLocation
                                  ? 'Centered on receiver\'s current location'
                                  : 'Preview shown on the map above',
                              style: GoogleFonts.manrope(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: Colors.black54,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Description
                  Text(
                    isUpdating
                        ? 'Would you like to update the Safe Zone to this area? You\'ll be notified when the receiver moves outside this area.'
                        : 'Would you like to mark this area as a Safe Zone? You\'ll be notified when the receiver moves outside this area.',
                    style: GoogleFonts.nunito(
                      fontSize: 14.5,
                      height: 1.45,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF4B5563),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Selected location summary card
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: _kSurface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: const Color(0xFFE5ECE9)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.location_on_outlined,
                              size: 18,
                              color: _kTealDark,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                fromReceiverLocation
                                    ? 'Receiver\'s Location'
                                    : 'Selected Map Area',
                                style: GoogleFonts.nunito(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w800,
                                  color: const Color(0xFF1F2937),
                                ),
                              ),
                            ),
                            if (fromReceiverLocation && updatedLabel.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: _kMintTint,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  updatedLabel.replaceFirst('Updated ', ''),
                                  style: GoogleFonts.manrope(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: _kTealDark,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        const Divider(height: 1, color: Color(0xFFE5ECE9)),
                        const SizedBox(height: 10),

                        // Radius adjustment
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Safe Zone Radius',
                              style: GoogleFonts.nunito(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: const Color(0xFF374151),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: _kTeal.withValues(alpha: 0.45),
                                ),
                              ),
                              child: Text(
                                LocationController.formatDistance(
                                  radius.toDouble(),
                                ),
                                style: GoogleFonts.manrope(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: _kTealDark,
                                ),
                              ),
                            ),
                          ],
                        ),
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: _kTeal,
                            inactiveTrackColor: _kTeal.withValues(alpha: 0.2),
                            thumbColor: _kTealDark,
                            overlayColor: _kTeal.withValues(alpha: 0.14),
                            trackHeight: 4,
                          ),
                          child: Slider(
                            value: radius.toDouble(),
                            min: LocationController.minSafeRadius.toDouble(),
                            max: LocationController.maxSafeRadius.toDouble(),
                            divisions: 49,
                            onChanged: isSaving
                                ? null
                                : (v) => controller.setPendingRadius(v.round()),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),

                  // Primary & Secondary CTAs
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            foregroundColor: const Color(0xFF4B5563),
                            side: const BorderSide(color: Color(0xFFD5DFDC)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: isSaving
                              ? null
                              : () => Navigator.of(context).pop(false),
                          child: Text(
                            'Cancel',
                            style: GoogleFonts.nunito(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            elevation: 0,
                            backgroundColor: _kTeal,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor:
                                _kTeal.withValues(alpha: 0.55),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: isSaving
                              ? null
                              : () async {
                                  final ok = await controller.saveGeofence(
                                    center,
                                    controller.pendingRadius.value,
                                  );
                                  if (ok && context.mounted) {
                                    Navigator.of(context).pop(true);
                                  }
                                },
                          child: isSaving
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Colors.white,
                                    ),
                                  ),
                                )
                              : Text(
                                  isUpdating
                                      ? 'Update Safe Zone'
                                      : 'Set Safe Zone',
                                  style: GoogleFonts.nunito(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

/// Shows a polished confirmation dialog before removing the active Safe Zone.
Future<void> showRemoveSafeZoneDialog({
  required BuildContext context,
  required LocationController controller,
}) async {
  await showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Remove Safe Zone',
    barrierColor: Colors.black.withValues(alpha: 0.3),
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (dialogContext, _, __) => _RemoveSafeZoneDialog(
      controller: controller,
    ),
    transitionBuilder: (_, animation, __, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class _RemoveSafeZoneDialog extends StatelessWidget {
  final LocationController controller;

  const _RemoveSafeZoneDialog({required this.controller});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Material(
        color: Colors.transparent,
        child: Dialog(
          elevation: 0,
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.symmetric(horizontal: 24),
          child: Container(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.12),
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Obx(() {
              final isRemoving = controller.isRemovingGeofence.value;

              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      color: _kDestructiveTint,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: const Icon(
                      Icons.remove_moderator_outlined,
                      color: _kDestructive,
                      size: 28,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Remove Safe Zone?',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: const Color(0xFF1F2937),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Are you sure you want to remove this Safe Zone? You will no longer receive notifications when the receiver leaves this area.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      fontSize: 14.5,
                      height: 1.45,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF4B5563),
                    ),
                  ),
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            foregroundColor: const Color(0xFF374151),
                            side: const BorderSide(color: Color(0xFFD5DFDC)),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: isRemoving
                              ? null
                              : () => Navigator.of(context).pop(),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'Keep Safe Zone',
                              style: GoogleFonts.nunito(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            elevation: 0,
                            backgroundColor: _kDestructive,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor:
                                _kDestructive.withValues(alpha: 0.6),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: isRemoving
                              ? null
                              : () async {
                                  final ok = await controller.removeGeofence();
                                  if (ok && context.mounted) {
                                    Navigator.of(context).pop();
                                  }
                                },
                          child: isRemoving
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Colors.white,
                                    ),
                                  ),
                                )
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    'Remove Safe Zone',
                                    style: GoogleFonts.nunito(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}
