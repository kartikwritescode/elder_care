import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../controllers/location_controller.dart';

const Color _kTeal = Color(0xFF7AB7A7);
const Color _kTealDark = Color(0xFF216E5D);
const Color _kTealSoft = Color(0xFFEDF7F4);
const Color _kPositiveGreen = Color(0xFF15803D);
const Color _kPositiveSoft = Color(0xFFECFDF3);
const Color _kAmber = Color(0xFFD97706);
const Color _kAmberSoft = Color(0xFFFFF7ED);
const Color _kAmberBorder = Color(0xFFFCD34D);
const Color _kDanger = Color(0xFFDC2626);
const Color _kDangerSoft = Color(0xFFFEF2F2);

/// Adaptive bottom panel for Safe Zone status, setup shortcut, removal,
/// and external Google Maps directions.
class SafeZoneBottomPanel extends StatelessWidget {
  final LocationController controller;
  final VoidCallback onUseReceiverLocation;
  final VoidCallback onRemoveSafeZone;
  final VoidCallback onDirections;

  const SafeZoneBottomPanel({
    super.key,
    required this.controller,
    required this.onUseReceiverLocation,
    required this.onRemoveSafeZone,
    required this.onDirections,
  });

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final status = controller.safeZoneStatus.value;
      final isOutside = status == SafeZoneStatus.outside;
      final hasReceiver = controller.hasValidReceiverLocation;
      final isLaunching = controller.isLaunchingDirections.value;
      final isRemoving = controller.isRemovingGeofence.value;
      final radius = controller.safeRadius.value;
      final distance = controller.distanceFromCenterMeters.value;
      final timeAgo = controller.timeAgo.value;
      final freshness = controller.locationFreshness.value;

      return AnimatedContainer(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
        decoration: BoxDecoration(
          color: isOutside ? const Color(0xFFFFFCF7) : Colors.white,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: isOutside
                ? _kAmberBorder.withValues(alpha: 0.75)
                : const Color(0xFFE6ECEA),
            width: isOutside ? 1.2 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: isOutside
                  ? _kAmber.withValues(alpha: 0.14)
                  : Colors.black.withValues(alpha: 0.09),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 240),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, animation) {
            return FadeTransition(
              opacity: animation,
              child: SizeTransition(
                sizeFactor: animation,
                axisAlignment: -1.0,
                child: child,
              ),
            );
          },
          child: status == SafeZoneStatus.none
              ? _NoSafeZoneContent(
                  key: const ValueKey('state_none'),
                  hasReceiver: hasReceiver,
                  timeAgo: timeAgo,
                  freshness: freshness,
                  isLaunching: isLaunching,
                  onUseReceiverLocation: onUseReceiverLocation,
                  onDirections: onDirections,
                )
              : _ActiveSafeZoneContent(
                  key: ValueKey('state_${status.name}_${distance != null}_${freshness.name}'),
                  status: status,
                  radiusMeters: radius,
                  distanceMeters: distance,
                  timeAgo: timeAgo,
                  freshness: freshness,
                  isLaunching: isLaunching,
                  isRemoving: isRemoving,
                  onDirections: onDirections,
                  onRemoveSafeZone: onRemoveSafeZone,
                ),
        ),
      );
    });
  }
}

class _NoSafeZoneContent extends StatelessWidget {
  final bool hasReceiver;
  final String timeAgo;
  final LocationFreshness freshness;
  final bool isLaunching;
  final VoidCallback onUseReceiverLocation;
  final VoidCallback onDirections;

  const _NoSafeZoneContent({
    super.key,
    required this.hasReceiver,
    required this.timeAgo,
    required this.freshness,
    required this.isLaunching,
    required this.onUseReceiverLocation,
    required this.onDirections,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _kTealSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.shield_outlined,
                color: _kTealDark,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          'No Safe Zone Set',
                          style: GoogleFonts.nunito(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w800,
                            color: const Color(0xFF1F2937),
                          ),
                        ),
                      ),
                      if (timeAgo.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        _TimeBadge(label: timeAgo, freshness: freshness),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Create a designated area to receive alerts when the receiver moves outside it.',
                    style: GoogleFonts.nunito(
                      fontSize: 12.8,
                      height: 1.32,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF6B7280),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Primary shortcut: Use Receiver's Current Location
        SizedBox(
          width: double.infinity,
          height: 44,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              elevation: 0,
              backgroundColor: _kTeal,
              foregroundColor: Colors.white,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              minimumSize: Size.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(13),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: onUseReceiverLocation,
            icon: const Icon(Icons.my_location_rounded, size: 18),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                'Use Receiver\'s Current Location',
                style: GoogleFonts.nunito(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),

        // Secondary row: Directions + subtle tap hint
        Row(
          children: [
            Expanded(
              child: _DirectionsButton(
                isLaunching: isLaunching,
                enabled: hasReceiver,
                onPressed: onDirections,
                outlined: true,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _ActiveSafeZoneContent extends StatelessWidget {
  final SafeZoneStatus status;
  final int radiusMeters;
  final double? distanceMeters;
  final String timeAgo;
  final LocationFreshness freshness;
  final bool isLaunching;
  final bool isRemoving;
  final VoidCallback onDirections;
  final VoidCallback onRemoveSafeZone;

  const _ActiveSafeZoneContent({
    super.key,
    required this.status,
    required this.radiusMeters,
    required this.distanceMeters,
    required this.timeAgo,
    required this.freshness,
    required this.isLaunching,
    required this.isRemoving,
    required this.onDirections,
    required this.onRemoveSafeZone,
  });

  @override
  Widget build(BuildContext context) {
    final bool isOutside = status == SafeZoneStatus.outside;
    final bool isReturned = status == SafeZoneStatus.returned;
    final bool waitingForLocation = distanceMeters == null;
    final bool isOutdated = freshness == LocationFreshness.outdated;
    final bool isStale = freshness == LocationFreshness.stale;

    final Color accentColor;
    final Color softBg;
    final IconData icon;
    final String heading;
    final String message;

    if (isOutdated) {
      accentColor = _kDanger;
      softBg = _kDangerSoft;
      icon = Icons.location_off_outlined;
      heading = 'Location Outdated';
      message =
          'No recent update from the receiver. Safe Zone status may not reflect their current location.';
    } else if (isOutside) {
      accentColor = _kAmber;
      softBg = _kAmberSoft;
      icon = Icons.warning_amber_rounded;
      heading = 'Receiver Outside Safe Zone';
      message = isStale
          ? 'Last known location was outside the Safe Zone (data is stale).'
          : 'The receiver has moved beyond the designated safe area.';
    } else if (isReturned) {
      accentColor = isStale ? _kAmber : _kPositiveGreen;
      softBg = isStale ? _kAmberSoft : _kPositiveSoft;
      icon = Icons.verified_user_outlined;
      heading = isStale ? 'Last Seen Back Inside' : 'Receiver Back Inside';
      message = isStale
          ? 'Last known update showed the receiver inside (data is stale).'
          : 'The receiver has returned to the Safe Zone.';
    } else {
      accentColor = isStale ? _kAmber : _kTealDark;
      softBg = isStale ? _kAmberSoft : _kTealSoft;
      icon = isStale ? Icons.history : Icons.verified_user_outlined;
      heading = isStale ? 'Safe Zone Active (Stale)' : 'Safe Zone Active';
      message = waitingForLocation
          ? 'Waiting for receiver\'s current location.'
          : isStale
              ? 'Last known location was inside the Safe Zone (update is stale).'
              : 'Receiver is inside the Safe Zone';
    }

    final radiusLabel =
        LocationController.formatDistance(radiusMeters.toDouble());
    final metaParts = <String>[
      '$radiusLabel radius',
      if (distanceMeters != null)
        '${LocationController.formatDistance(distanceMeters!)} away',
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Status header row
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: softBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: accentColor, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: accentColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          heading,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.nunito(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: isOutside
                                ? const Color(0xFF92400E)
                                : const Color(0xFF1F2937),
                          ),
                        ),
                      ),
                      if (timeAgo.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        _TimeBadge(label: timeAgo, freshness: freshness),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    message,
                    style: GoogleFonts.nunito(
                      fontSize: 13,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                      color: isOutside
                          ? const Color(0xFFB45309)
                          : const Color(0xFF4B5563),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        // Compact location & radius strip
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          decoration: BoxDecoration(
            color: isOutside
                ? _kAmberSoft.withValues(alpha: 0.7)
                : const Color(0xFFF6F8F7),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Row(
            children: [
              Icon(
                Icons.location_on_outlined,
                size: 15,
                color: isOutside ? _kAmber : _kTealDark,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  metaParts.join(' • '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.manrope(
                    fontSize: 11.8,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF4B5563),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 11),

        // Action buttons
        Row(
          children: [
            Expanded(
              child: _DirectionsButton(
                isLaunching: isLaunching,
                enabled: true,
                onPressed: onDirections,
                outlined: false,
                tintColor: isOutside ? _kAmber : _kTeal,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Semantics(
                button: true,
                enabled: !isRemoving,
                label: 'Remove Safe Zone',
                excludeSemantics: true,
                onTap: isRemoving ? null : onRemoveSafeZone,
                child: SizedBox(
                  height: 42,
                  child: Material(
                    color: _kDangerSoft.withValues(alpha: 0.6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: _kDanger.withValues(alpha: 0.25)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      splashColor: _kDanger.withValues(alpha: 0.14),
                      highlightColor: _kDanger.withValues(alpha: 0.08),
                      onTap: isRemoving ? null : onRemoveSafeZone,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                              color: _kDanger,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  'Remove Safe Zone',
                                  style: GoogleFonts.nunito(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: _kDanger,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _DirectionsButton extends StatelessWidget {
  final bool isLaunching;
  final bool enabled;
  final VoidCallback onPressed;
  final bool outlined;
  final Color tintColor;

  const _DirectionsButton({
    required this.isLaunching,
    required this.enabled,
    required this.onPressed,
    required this.outlined,
    this.tintColor = _kTeal,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    final Color bgColor = outlined
        ? (enabled
            ? _kTealSoft.withValues(alpha: 0.6)
            : const Color(0xFFF3F4F6))
        : tintColor;
    final Color fgColor = outlined
        ? (enabled ? _kTealDark : Colors.black38)
        : Colors.white;
    final BorderSide side = outlined
        ? BorderSide(
            color: enabled
                ? _kTeal.withValues(alpha: 0.45)
                : const Color(0xFFE5E7EB),
          )
        : BorderSide.none;

    return Semantics(
      button: true,
      label: 'Open directions to care receiver',
      child: SizedBox(
        height: 42,
      child: Material(
        color: bgColor,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: side,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: radius,
          splashColor: outlined
              ? _kTeal.withValues(alpha: 0.18)
              : Colors.white.withValues(alpha: 0.22),
          highlightColor: outlined
              ? _kTeal.withValues(alpha: 0.1)
              : Colors.white.withValues(alpha: 0.1),
          onTap: isLaunching ? null : onPressed,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: outlined ? 12 : 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.directions_outlined, size: 18, color: fgColor),
                const SizedBox(width: 6),
                Flexible(
                  child: isLaunching
                      ? ShieldSilkDrawLoader(
                          size: 22,
                          color: fgColor,
                          checkColor: fgColor,
                        )
                      : FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            'Directions to Receiver',
                            style: GoogleFonts.nunito(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: fgColor,
                            ),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class _TimeBadge extends StatelessWidget {
  final String label;
  final LocationFreshness freshness;

  const _TimeBadge({
    required this.label,
    this.freshness = LocationFreshness.fresh,
  });

  @override
  Widget build(BuildContext context) {
    final compact = label.replaceFirst('Updated ', '');
    final isOutdated = freshness == LocationFreshness.outdated;
    final isStale = freshness == LocationFreshness.stale;

    final Color bgColor = isOutdated
        ? _kDangerSoft
        : isStale
            ? _kAmberSoft
            : const Color(0xFFF1F5F4);
    final Color fgColor = isOutdated
        ? _kDanger
        : isStale
            ? _kAmber
            : const Color(0xFF6B7280);
    final Color borderColor = isOutdated
        ? _kDanger.withValues(alpha: 0.35)
        : isStale
            ? _kAmberBorder
            : Colors.transparent;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isOutdated || isStale) ...[
            Icon(
              isOutdated ? Icons.warning_amber_rounded : Icons.history,
              size: 11,
              color: fgColor,
            ),
            const SizedBox(width: 3),
          ],
          Text(
            compact,
            style: GoogleFonts.manrope(
              fontSize: 10.5,
              fontWeight: isOutdated || isStale ? FontWeight.w700 : FontWeight.w600,
              color: fgColor,
            ),
          ),
        ],
      ),
    );
  }
}
