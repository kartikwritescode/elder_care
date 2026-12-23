import '../../../app/utils/app_snackbar.dart';
import '../../auth/controllers/auth_controller.dart';
import '../../caregiver/controllers/care_link_controller.dart';
import '../../dashboard/views/main_scaffold.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

class CareIdDisplayScreen extends StatefulWidget {
  final String careId;

  const CareIdDisplayScreen({super.key, required this.careId});

  @override
  State<CareIdDisplayScreen> createState() => _CareIdDisplayScreenState();
}

class _CareIdDisplayScreenState extends State<CareIdDisplayScreen> {
  late final CareLinkController _careLinkController;

  @override
  void initState() {
    super.initState();
    _careLinkController = Get.isRegistered<CareLinkController>()
        ? Get.find<CareLinkController>()
        : Get.put(CareLinkController(), permanent: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_careLinkController.activeInvite.value == null) {
        _careLinkController.createInvite();
      }
      _careLinkController.fetchPendingConsents();
    });
  }

  @override
  Widget build(BuildContext context) {
    final h = Get.height;
    final w = Get.width;

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
    ));

    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: Colors.white,

      body: Container(
        height: h,
        width: w,

        /// SAME CREAMISH THEME + BG IMAGE AS LOGIN SCREEN
        decoration: const BoxDecoration(
          image: DecorationImage(
            image: AssetImage("assets/auth/login_bg.png"),
            fit: BoxFit.cover,
            opacity: 0.12,
          ),
          gradient: LinearGradient(
            colors: [Color(0xFFeaf4f2), Color(0xFFfdfaf6)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),

        padding: EdgeInsets.symmetric(horizontal: w * 0.08),

        child: SafeArea(
          child: Stack(
            children: [
              Positioned(
                top: 8,
                right: 0,
                child: IconButton(
                  tooltip: 'Log Out',
                  icon: const Icon(Icons.logout, color: Colors.black54),
                  onPressed: () {
                    if (Get.isRegistered<AuthController>()) {
                      Get.find<AuthController>().logOut();
                    }
                  },
                ),
              ),
              SingleChildScrollView(
                padding: EdgeInsets.only(top: h * 0.08, bottom: 24),
                child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
            /// LOGO (same style as login)
            ExcludeSemantics(
              child: Image.asset(
                'assets/images/eldercare_logo.png',
                height: (h * 0.16).clamp(96.0, 160.0),
              ),
            ),
            const SizedBox(height: 12),

            Text(
              "Your One-Time Invite Code",
              style: GoogleFonts.nunito(
                fontSize: w * 0.068,
                fontWeight: FontWeight.w800,
                color: Colors.black87,
              ),
              textAlign: TextAlign.center,
            ),

            const SizedBox(height: 8),

            Text(
              "Share this single-use code with your caregiver. It expires in 30 minutes and requires your approval.",
              style: GoogleFonts.nunito(
                fontSize: w * 0.037,
                color: Colors.black54,
              ),
              textAlign: TextAlign.center,
            ),

            const SizedBox(height: 24),

            /// INVITE CODE CARD
            Obx(() {
              final invite = _careLinkController.activeInvite.value;
              final displayCode = invite?.formattedCode ?? 'Generating...';
              return Semantics(
                button: invite != null,
                label: invite == null
                    ? 'Generating invite code'
                    : 'Invite code ${invite.formattedCode}. Double tap to copy.',
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: invite == null
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: invite.code));
                          AppSnackbar.show("Copied!", "Invite code copied to clipboard.",
                              snackPosition: SnackPosition.BOTTOM);
                        },
                  child: Card(
                    elevation: 12,
                    shadowColor: Colors.black26,
                    color: Colors.white.withAlpha(120),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(w * 0.06),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: w * 0.06,
                        vertical: h * 0.03,
                      ),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Flexible(
                                child: Text(
                                  displayCode,
                                  textAlign: TextAlign.center,
                                  style: GoogleFonts.nunito(
                                    fontSize: w * 0.06,
                                    fontWeight: FontWeight.bold,
                                    color: const Color(0xFF7AB7A7),
                                    letterSpacing: 2,
                                  ),
                                ),
                              ),
                              if (invite != null) ...[
                                SizedBox(width: w * 0.03),
                                Icon(Icons.copy,
                                    color: Colors.grey.shade600, size: w * 0.06),
                              ],
                            ],
                          ),
                          const SizedBox(height: 10),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            onPressed: _careLinkController.isLoading.value
                                ? null
                                : () => _careLinkController.createInvite(),
                            icon: const Icon(Icons.refresh, size: 18),
                            label: const Text("Generate New Code"),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),

            const SizedBox(height: 20),

            Obx(() {
              final requests = _careLinkController.pendingConsents;
              if (requests.isEmpty) {
                return TextButton.icon(
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: () => _careLinkController.fetchPendingConsents(),
                  icon: const Icon(Icons.sync, size: 18),
                  label: const Text("Check for caregiver requests"),
                );
              }
              return Column(
                children: requests.map((req) {
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: ListTile(
                      title: Text("${req.caregiverName} wants to connect"),
                      subtitle: const Text("Approve only if you trust this person."),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Reject',
                            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                            icon: const Icon(Icons.close, color: Colors.redAccent),
                            onPressed: () => _careLinkController.respondToConsent(
                              req.consentId,
                              approve: false,
                            ),
                          ),
                          IconButton(
                            tooltip: 'Approve',
                            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                            icon: const Icon(Icons.check_circle, color: Colors.green),
                            onPressed: () async {
                              final ok = await _careLinkController.respondToConsent(
                                req.consentId,
                                approve: true,
                              );
                              if (ok) {
                                Get.offAll(() => const MainScaffold());
                              }
                            },
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(),
              );
            }),

            const SizedBox(height: 24),

            /// BUTTON (SAME STYLE AS LOGIN BUTTON)
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: () => Get.offAll(() => const MainScaffold()),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF7AB7A7),
                  foregroundColor: Colors.white,
                  elevation: 6,
                  minimumSize: Size(double.infinity, h * 0.065),
                  textStyle: GoogleFonts.nunito(
                    fontSize: w * 0.045,
                    fontWeight: FontWeight.bold,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(w * 0.04),
                  ),
                ),
                child: const Text("Continue to Dashboard"),
              ),
            ),

            const SizedBox(height: 24),
                ],
              ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
