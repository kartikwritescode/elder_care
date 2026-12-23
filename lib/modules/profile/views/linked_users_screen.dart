import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../../../app/widgets/app_cached_image.dart';
import '../../../core/models/user_model.dart';
import '../../auth/controllers/auth_controller.dart';
import '../controllers/linked_users_controller.dart';

class LinkedUsersScreen extends StatelessWidget {
  LinkedUsersScreen({super.key});

  final LinkedUsersController controller = Get.put(LinkedUsersController());
  final AuthController auth = Get.find<AuthController>();

  @override
  Widget build(BuildContext context) {
    final w = Get.width;
    final h = Get.height;

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: Colors.transparent,
        systemOverlayStyle: SystemUiOverlayStyle.dark.copyWith(
          statusBarColor: Colors.transparent,
        ),
        title: Text(
          auth.user.value?.role == 'receiver'
              ? "My Caregivers"
              : "Manage Care Receivers",
          style: GoogleFonts.nunito(
            color: Colors.black87,
            fontWeight: FontWeight.bold,
          ),
        ),
        leading: IconButton(
          tooltip: 'Back',
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          icon: const Icon(Icons.arrow_back, color: Colors.black),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          IconButton(
            tooltip: auth.user.value?.role == 'receiver'
                ? 'Generate Invite Code'
                : 'Add Care Receiver',
            icon: Icon(
              auth.user.value?.role == 'receiver' ? Icons.qr_code_2 : Icons.add,
              color: Colors.black,
              size: 28,
            ),
            onPressed: () {
              if (auth.user.value?.role == 'receiver') {
                controller.showCreateInviteDialog();
              } else {
                controller.showAddDialog();
              }
            },
          ),
        ],
      ),

      body: Obx(() {
        if (controller.isLoading.value) {
          return const Center(
            child: ShieldSilkDrawLoader(size: 76),
          );
        }

        if (controller.linkedUsers.isEmpty && controller.pendingConsents.isEmpty) {
          return Center(
            child: Text(
              "No linked users found.",
              style: GoogleFonts.nunito(
                color: Colors.black54,
                fontSize: 16,
              ),
            ),
          );
        }

        return ListView(
          padding: EdgeInsets.symmetric(horizontal: w * 0.05, vertical: h * 0.015),
          children: [
            if (controller.pendingConsents.isNotEmpty) ...[
              Text(
                "Pending Requests",
                style: GoogleFonts.nunito(
                  fontSize: w * 0.042,
                  fontWeight: FontWeight.w800,
                  color: Colors.black87,
                ),
              ),
              const SizedBox(height: 8),
              ...controller.pendingConsents.map((req) => Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  title: Text("${req.caregiverName} wants to connect"),
                  subtitle: const Text("Approve only if you trust this person."),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Reject',
                        icon: const Icon(Icons.close, color: Colors.redAccent),
                        onPressed: () => controller.respondToConsent(
                          req.consentId,
                          approve: false,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Approve',
                        icon: const Icon(Icons.check_circle, color: Colors.green),
                        onPressed: () => controller.respondToConsent(
                          req.consentId,
                          approve: true,
                        ),
                      ),
                    ],
                  ),
                ),
              )),
              const SizedBox(height: 12),
            ],
            ...controller.linkedUsers.map((UserModel user) => Container(
              margin: EdgeInsets.only(bottom: h * 0.02),
              padding: EdgeInsets.all(w * 0.04),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(w * 0.05),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 8,
                    offset: Offset(0, 3),
                  )
                ],
              ),
              child: Row(
                children: [
                  AppCachedAvatar(
                    radius: w * 0.10,
                    backgroundColor: Colors.grey.shade200,
                    imageUrl: (user.profileImage != null && user.profileImage!.startsWith("http"))
                        ? user.profileImage
                        : null,
                    iconFallback: Icons.person,
                    iconColor: Colors.grey,
                  ),

                  SizedBox(width: w * 0.04),

                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          user.fullName ?? "Unknown",
                          style: GoogleFonts.nunito(
                            fontSize: w * 0.045,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(height: 4),
                        Text(
                          (user.role ?? 'linked').toUpperCase(),
                          style: GoogleFonts.nunito(
                            color: Colors.black54,
                            fontSize: w * 0.032,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),

                  IconButton(
                    tooltip: 'Remove link with ${user.fullName ?? 'user'}',
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    icon: Icon(Icons.remove_circle_outline,
                        color: Colors.redAccent, size: w * 0.08),
                    onPressed: () => controller.removeLink(user),
                  ),
                ],
              ),
            )),
          ],
        );
      }),
    );
  }
}
