import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../app/utils/user_error_messages.dart';
import '../../../core/config/app_config.dart';
import '../controllers/carereceiver_dashboard_controller.dart';

class SOSFab extends StatelessWidget {
  final ReceiverDashboardController controller;
  const SOSFab(this.controller, {super.key});

  static Future<void> _dialEmergency() async {
    final uri = Uri(scheme: 'tel', path: AppConfig.emergencyNumber);
    try {
      await launchUrl(uri);
    } catch (_) {
      AppSnackbar.show(
        'Dial ${AppConfig.emergencyNumber}',
        'Please call emergency services (${AppConfig.emergencyNumber}) from your phone dialer.',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final sending = controller.isSendingSOS.value;
      final label = sending
          ? 'Sending Emergency SOS alert'
          : 'Emergency SOS. Double tap for help options.';

      return Semantics(
        button: true,
        enabled: !sending,
        liveRegion: sending,
        label: label,
        excludeSemantics: true,
        onTap: sending ? null : () => showConfirmDialog(context, controller),
        child: FloatingActionButton.extended(
          tooltip: 'Emergency SOS',
          heroTag: 'sos_fab',
          backgroundColor: sending ? Colors.red.shade300 : Colors.red,
          elevation: 8,
          onPressed:
              sending ? null : () => showConfirmDialog(context, controller),
          icon: sending
              ? const ShieldSilkDrawLoader(
                  size: 26,
                  color: Colors.white,
                  checkColor: Colors.white,
                )
              : const Icon(
                  Icons.warning_amber_rounded,
                  color: Colors.white,
                  size: 26,
                ),
          label: Text(
            sending ? 'SENDING...' : 'SOS',
            style: GoogleFonts.nunito(
              fontSize: 16,
              fontWeight: FontWeight.w900,
              color: Colors.white,
              letterSpacing: 1.2,
            ),
          ),
        ),
      );
    });
  }

  /// Opens the non-dismissible-outside SOS confirmation dialog so shaky hands
  /// tapping outside the modal can never accidentally cancel an emergency call.
  static void showConfirmDialog(
    BuildContext context,
    ReceiverDashboardController controller,
  ) {
    if (Get.isDialogOpen == true || controller.isSendingSOS.value) return;

    bool confirmed = false;
    UserErrorMessages.announce(
      context,
      'Emergency SOS options. Call ${AppConfig.emergencyNumber}, notify your caregiver, or tap Cancel.',
    );

    Get.dialog(
      Builder(
        builder: (dialogContext) => Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
          child: SingleChildScrollView(
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0xFFeaf4f2), Colors.white],
                ),
                borderRadius: BorderRadius.all(Radius.circular(22)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 46,
                    color: Colors.red.shade600,
                  ),
                  const SizedBox(height: 12),
                  Semantics(
                    header: true,
                    child: Text(
                      'Emergency SOS',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.nunito(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Attempts to alert your caregiver with your location using internet and push notifications. Delivery is not guaranteed.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      color: Colors.black54,
                      fontSize: 13.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'For life-threatening emergencies, call ${AppConfig.emergencyNumber} directly.',
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      color: Colors.red.shade700,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () {
                        Navigator.of(dialogContext).pop();
                        _dialEmergency();
                      },
                      icon: Icon(Icons.call, color: Colors.red.shade700, size: 18),
                      label: Text(
                        'Call ${AppConfig.emergencyNumber} Now',
                        textAlign: TextAlign.center,
                        style: GoogleFonts.nunito(
                          color: Colors.red.shade700,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(color: Colors.red.shade300),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final scale =
                          MediaQuery.textScalerOf(context).scale(1.0);
                      final stackVertically =
                          scale >= 1.5 || constraints.maxWidth < 260;

                      final cancelButton = TextButton(
                        onPressed: () {
                          if (!confirmed) {
                            confirmed = true;
                            Navigator.of(dialogContext).pop();
                          }
                        },
                        child: Text(
                          'Cancel',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.nunito(color: Colors.grey.shade700),
                        ),
                      );

                      final notifyButton = ElevatedButton(
                        onPressed: () async {
                          if (confirmed || controller.isSendingSOS.value) {
                            return;
                          }
                          confirmed = true;
                          Navigator.of(dialogContext).pop();
                          await Future.delayed(
                            const Duration(milliseconds: 120),
                          );
                          if (!controller.isClosed) {
                            await controller.sendSOS();
                          }
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red.shade600,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: Text(
                          'Notify Caregiver',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.nunito(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      );

                      if (stackVertically) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            notifyButton,
                            const SizedBox(height: 8),
                            cancelButton,
                          ],
                        );
                      }

                      return Row(
                        children: [
                          Expanded(child: cancelButton),
                          const SizedBox(width: 8),
                          Expanded(child: notifyButton),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      barrierDismissible: false,
    );
  }
}
