import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../../auth/controllers/auth_controller.dart';
import '../controllers/care_link_controller.dart';

class CareLinkScreen extends StatelessWidget {
  CareLinkScreen({super.key});

  final CareLinkController controller = Get.isRegistered<CareLinkController>()
      ? Get.find<CareLinkController>()
      : Get.put(CareLinkController());

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final h = size.height;
    final w = size.width;

    return Scaffold(
      backgroundColor: Colors.white,
      body: Container(
        height: h,
        width: w,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFFeaf4f2), Color(0xFFfdfaf6)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
          image: DecorationImage(
            image: ResizeImage(
              AssetImage("assets/images/role2.png"),
              width: 720,
            ),
            fit: BoxFit.cover,
            opacity: 0.08,
          ),
        ),
        child: SafeArea(
          child: Stack(
            children: [
              Positioned(
                top: 8,
                right: 12,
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
              Center(
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(horizontal: w * 0.08),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        "Build Your Care Connection",
                        textAlign: TextAlign.center,
                        style: GoogleFonts.nunito(
                          fontSize: w * 0.08,
                          fontWeight: FontWeight.w700,
                          color: Colors.black87,
                        ),
                      ),
                      SizedBox(height: h * 0.01),
                      Text(
                        "Enter the 12-character invite code from your care receiver.",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: w * 0.04,
                          color: Colors.black54,
                        ),
                      ),
                      SizedBox(height: h * 0.05),
                      TextField(
                        controller: controller.careIdController,
                        textCapitalization: TextCapitalization.characters,
                        textAlign: TextAlign.center,
                        maxLength: 14, // allows XXXX-XXXX-XXXX
                        style: TextStyle(
                          fontSize: w * 0.055,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                          color: Colors.black87,
                        ),
                        decoration: InputDecoration(
                          hintText: "XXXX-XXXX-XXXX",
                          counterText: "",
                          filled: true,
                          fillColor: Colors.white,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 18,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(color: Colors.grey.shade300),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(
                              color: Colors.teal.shade300,
                              width: 2,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: h * 0.02),
                      Text(
                        "For safety, the care receiver must approve your request before you can connect.",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: w * 0.033,
                          color: Colors.black45,
                        ),
                      ),
                      SizedBox(height: h * 0.04),
                      Obx(
                        () => ElevatedButton(
                          onPressed: controller.isLoading.value
                              ? null
                              : () => controller.linkToReceiver(),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF7AB7A7),
                            foregroundColor: Colors.white,
                            minimumSize: Size(double.infinity, h * 0.065),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(w * 0.04),
                            ),
                            elevation: 6,
                          ),
                          child: controller.isLoading.value
                              ? SizedBox(
                                  height: w * 0.072,
                                  width: w * 0.072,
                                  child: ShieldSilkDrawLoader(
                                    size: w * 0.072,
                                    color: Colors.white,
                                    checkColor: Colors.white,
                                  ),
                                )
                              : Text(
                                  "Send Link Request",
                                  style: TextStyle(
                                    fontSize: w * 0.048,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        ),
                      ),
                      SizedBox(height: h * 0.02),
                      TextButton(
                        onPressed: () {
                          final uid = controller.supabase.auth.currentUser?.id;
                          if (uid != null && Get.isRegistered<AuthController>()) {
                            Get.find<AuthController>()
                                .fetchRoleAndNavigate(uid, forceRemote: true);
                          }
                        },
                        child: const Text("I've been approved — check status"),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Properly disposes all 6 [TextEditingController]s and [FocusNode]s on unmount (M-05).
class OtpInputRow extends StatefulWidget {
  final double width;
  final ValueChanged<String> onChanged;

  const OtpInputRow({
    super.key,
    required this.width,
    required this.onChanged,
  });

  @override
  State<OtpInputRow> createState() => OtpInputRowState();
}

class OtpInputRowState extends State<OtpInputRow> {
  static const int _length = 6;

  @visibleForTesting
  late final List<TextEditingController> boxes;

  @visibleForTesting
  late final List<FocusNode> nodes;

  bool _isUpdatingPaste = false;

  @override
  void initState() {
    super.initState();
    boxes = List.generate(_length, (_) => TextEditingController());
    nodes = List.generate(_length, (_) => FocusNode());
  }

  @override
  void dispose() {
    for (final c in boxes) {
      c.dispose();
    }
    for (final n in nodes) {
      n.dispose();
    }
    super.dispose();
  }

  void _emitValue() {
    widget.onChanged(boxes.map((e) => e.text).join());
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.width;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: List.generate(_length, (index) {
        return SizedBox(
          width: w * 0.12,
          height: w * 0.14,
          child: TextField(
            controller: boxes[index],
            focusNode: nodes[index],
            textAlign: TextAlign.center,
            textAlignVertical: TextAlignVertical.center,
            keyboardType: TextInputType.number,
            style: TextStyle(
              height: 1.1,
              fontSize: w * 0.065,
              fontWeight: FontWeight.bold,
              color: Colors.black87,
            ),
            decoration: InputDecoration(
              counterText: "",
              filled: true,
              fillColor: Colors.white,
              contentPadding: EdgeInsets.zero,
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: Colors.grey.shade300),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(14),
                borderSide: BorderSide(color: Colors.teal.shade300, width: 2),
              ),
            ),
            onChanged: (value) {
              if (_isUpdatingPaste) return;

              if (value.length > 1) {
                _isUpdatingPaste = true;
                final chars = value.split('');
                for (int j = 0; j < _length; j++) {
                  boxes[j].text = j < chars.length ? chars[j] : '';
                }
                _isUpdatingPaste = false;
                FocusScope.of(context).unfocus();
                _emitValue();
                return;
              }

              if (value.isNotEmpty) {
                if (index < _length - 1) {
                  FocusScope.of(context).requestFocus(nodes[index + 1]);
                } else {
                  FocusScope.of(context).unfocus();
                }
              } else if (index > 0) {
                FocusScope.of(context).requestFocus(nodes[index - 1]);
              }

              _emitValue();
            },
          ),
        );
      }),
    );
  }
}
