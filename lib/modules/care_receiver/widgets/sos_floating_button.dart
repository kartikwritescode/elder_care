import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

import '../controllers/carereceiver_dashboard_controller.dart';

class SOSFab extends StatelessWidget {
  final ReceiverDashboardController controller;
  const SOSFab(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final sending = controller.isSendingSOS.value;
      return Semantics(
        button: true,
        label: sending ? "Sending Emergency SOS alert" : "Trigger Emergency SOS alert",
        child: FloatingActionButton.extended(
          tooltip: 'Emergency SOS',
          heroTag: 'sos_fab',
        backgroundColor: sending ? Colors.red.shade300 : Colors.red,
        elevation: 8,
        onPressed: sending ? null : () => _confirmSOS(context),
        icon: sending
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Colors.white,
                ),
              )
            : const Icon(
                Icons.warning_amber_rounded,
                color: Colors.white,
                size: 26,
              ),
        label: Text(
          sending ? "SENDING..." : "SOS",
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

  void _confirmSOS(BuildContext context) {
    bool confirmed = false;

    Get.dialog(
      Builder(
        builder: (dialogContext) => Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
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
                Icon(Icons.warning_amber_rounded,
                    size: 46, color: Colors.red.shade600),
                const SizedBox(height: 12),
                Text(
                  "Emergency SOS",
                  style: GoogleFonts.nunito(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  "This will immediately notify your caregiver with your location.",
                  textAlign: TextAlign.center,
                  style: GoogleFonts.nunito(color: Colors.black54),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        onPressed: () {
                          if (!confirmed) {
                            confirmed = true;
                            Navigator.of(dialogContext).pop();
                          }
                        },
                        child: Text(
                          "Cancel",
                          style: GoogleFonts.nunito(color: Colors.grey),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: () async {
                          if (confirmed || controller.isSendingSOS.value) return;
                          confirmed = true;
                          Navigator.of(dialogContext).pop();
                          await Future.delayed(const Duration(milliseconds: 120));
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
                          "SEND SOS",
                          style: GoogleFonts.nunito(
                            color: Colors.white,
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
      ),
      barrierDismissible: true,
    );
  }
}
