import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:health/health.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../app/utils/app_snackbar.dart';

const MethodChannel _healthSettingsChannel = MethodChannel('eldercare/health');

const Color _hcSurface = Color(0xFFF9FCFB);
const Color _hcMint = Color(0xFFE6F3EF);
const Color _hcBorder = Color(0xFFD9E6E2);
const Color _hcTeal = Color(0xFF7AB7A7);
const Color _hcTealDeep = Color(0xFF2F5D58);
const Color _hcMuted = Color(0xFF5F6F6B);

/// Opens the Health Connect permissions screen for ElderCare on Android 14+,
/// falling back to Health Connect settings or app settings so tapping never
/// silently fails.
Future<bool> openHealthConnectPermissionsScreen() async {
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    try {
      final opened = await _healthSettingsChannel
          .invokeMethod<bool>('openHealthConnectSettings');
      if (opened == true) return true;
    } catch (e) {
      debugPrint('Health Connect settings intent error: $e');
    }
  }
  try {
    return await openAppSettings();
  } catch (e) {
    debugPrint('Fallback openAppSettings error: $e');
    return false;
  }
}

Future<T?> _showElderCareHealthModal<T>({
  required BuildContext context,
  required Widget child,
}) {
  return Get.generalDialog<T>(
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.42),
    transitionDuration: const Duration(milliseconds: 260),
    transitionBuilder: (_, animation, __, modalChild) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.95, end: 1.0).animate(curved),
          child: modalChild,
        ),
      );
    },
    pageBuilder: (dialogContext, _, __) => child,
  );
}

class _HealthDialogCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final String? note;
  final String secondaryLabel;
  final String primaryLabel;
  final VoidCallback onSecondary;
  final VoidCallback onPrimary;

  const _HealthDialogCard({
    required this.icon,
    required this.title,
    required this.body,
    this.note,
    required this.secondaryLabel,
    required this.primaryLabel,
    required this.onSecondary,
    required this.onPrimary,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: (MediaQuery.sizeOf(context).width * 0.84).clamp(280.0, 380.0),
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
          decoration: BoxDecoration(
            color: _hcSurface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: _hcBorder),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.12),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: const BoxDecoration(
                  color: _hcMint,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 28, color: _hcTealDeep),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: GoogleFonts.nunito(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: _hcTealDeep,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                body,
                textAlign: TextAlign.center,
                style: GoogleFonts.nunito(
                  fontSize: 14,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                  color: _hcMuted,
                ),
              ),
              if (note != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF1F7F5),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _hcBorder),
                  ),
                  child: Text(
                    note!,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      fontSize: 12,
                      height: 1.38,
                      fontWeight: FontWeight.w600,
                      color: const Color(0xFF4F6560),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: onSecondary,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 46),
                        foregroundColor: _hcMuted,
                        side: const BorderSide(color: _hcBorder),
                        backgroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        secondaryLabel,
                        style: GoogleFonts.nunito(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: onPrimary,
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 46),
                        elevation: 0,
                        backgroundColor: _hcTeal,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        primaryLabel,
                        style: GoogleFonts.nunito(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Optional install/update prompt styled to match ElderCare's palette.
Future<void> showHealthConnectDialog({bool needsUpdate = false}) async {
  final ctx = Get.context;
  if (ctx == null || Get.isDialogOpen == true) return;

  await _showElderCareHealthModal<void>(
    context: ctx,
    child: _HealthDialogCard(
      icon: Icons.directions_walk_rounded,
      title: needsUpdate ? 'Update Health Connect' : 'Optional Step Tracking',
      body: needsUpdate
          ? 'Health Connect needs an update before ElderCare can read your daily steps.'
          : 'ElderCare can read daily steps through Health Connect. If you don’t use step tracking or a fitness watch, you can skip this.',
      note: 'You can always connect it later from the banner on your home screen.',
      secondaryLabel: 'Not now',
      primaryLabel: needsUpdate ? 'Update' : 'Get it',
      onSecondary: () {
        if (Get.isDialogOpen == true) Get.back();
      },
      onPrimary: () async {
        if (Get.isDialogOpen == true) Get.back();
        final health = Health();
        try {
          await health.installHealthConnect();
        } catch (e) {
          debugPrint('Health Connect install error: $e');
          final opened = await openHealthConnectPermissionsScreen();
          if (!opened) {
            AppSnackbar.show(
              'Health Connect Unavailable',
              'This phone does not support Health Connect right now.',
              snackPosition: SnackPosition.BOTTOM,
              backgroundColor: _hcSurface,
              colorText: _hcTealDeep,
            );
          }
        }
      },
    ),
  );
}

/// Prominent disclosure dialog required before requesting Health Connect READ_STEPS.
Future<bool> showHealthConnectDisclosureDialog() async {
  final ctx = Get.context;
  if (ctx == null || Get.isDialogOpen == true) return false;

  final agreed = await _showElderCareHealthModal<bool>(
    context: ctx,
    child: _HealthDialogCard(
      icon: Icons.directions_walk_rounded,
      title: 'Connect Step Tracking',
      body:
          'ElderCare reads your daily step count from Health Connect solely to show your activity progress to you and your linked caregiver(s).',
      note:
          'Optional · Never used for ads, insurance, credit, or employment. You can revoke access anytime in Health Connect settings.',
      secondaryLabel: 'Not now',
      primaryLabel: 'Allow',
      onSecondary: () {
        if (Get.isDialogOpen == true) Get.back(result: false);
      },
      onPrimary: () {
        if (Get.isDialogOpen == true) Get.back(result: true);
      },
    ),
  );
  return agreed == true;
}
