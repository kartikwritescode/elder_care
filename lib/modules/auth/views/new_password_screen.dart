// presentation/screens/auth/new_password_screen.dart
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../modules/auth/controllers/auth_controller.dart';
import 'login_screen.dart';

class NewPasswordScreen extends StatefulWidget {
  const NewPasswordScreen({super.key});

  @override
  State<NewPasswordScreen> createState() => _NewPasswordScreenState();
}

class _NewPasswordScreenState extends State<NewPasswordScreen> {
  final AuthController authController = Get.find<AuthController>();
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController newPassController;
  late final TextEditingController confirmPassController;

  @override
  void initState() {
    super.initState();
    newPassController = TextEditingController();
    confirmPassController = TextEditingController();
  }

  @override
  void dispose() {
    newPassController.dispose();
    confirmPassController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final h = size.height;
    final w = size.width;

    return Obx(
      () => PopScope(
        canPop: !authController.isLoading.value,
        child: Scaffold(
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
        child: Center(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: w * 0.08),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    "Set New Password",
                    style: GoogleFonts.nunito(
                      fontSize: w * 0.07,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  SizedBox(height: h * 0.02),
                  Text(
                    "Create a new password for your account.",
                    style: GoogleFonts.nunito(
                      fontSize: w * 0.04,
                      color: Colors.black54,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  SizedBox(height: h * 0.04),
                  TextFormField(
                    controller: newPassController,
                    maxLength: 128,
                    obscureText: true,
                    validator: AuthController.validatePassword,
                    decoration: InputDecoration(
                      hintText: "New Password",
                      counterText: "",
                      filled: true,
                      fillColor: Colors.white,
                      prefixIcon: Icon(
                        Icons.lock_outline,
                        color: Colors.teal.shade400,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide:
                            BorderSide(color: Colors.teal.shade400, width: 2),
                      ),
                    ),
                  ),
                  SizedBox(height: h * 0.02),
                  TextFormField(
                    controller: confirmPassController,
                    maxLength: 128,
                    obscureText: true,
                    validator: (v) => v != newPassController.text
                        ? 'Passwords do not match'
                        : null,
                    decoration: InputDecoration(
                      hintText: "Confirm Password",
                      counterText: "",
                      filled: true,
                      fillColor: Colors.white,
                      prefixIcon: Icon(
                        Icons.lock_outline,
                        color: Colors.teal.shade400,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide:
                            BorderSide(color: Colors.teal.shade400, width: 2),
                      ),
                    ),
                  ),
                  SizedBox(height: h * 0.04),
                  Obx(
                    () => ElevatedButton(
                      onPressed: authController.isLoading.value
                          ? null
                          : () {
                              if (_formKey.currentState!.validate()) {
                                authController.setNewPassword(
                                  newPassController.text.trim(),
                                );
                              }
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF7AB7A7),
                        minimumSize: Size(double.infinity, h * 0.065),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      child: authController.isLoading.value
                          ? const ShieldSilkDrawLoader(
                              size: 28,
                              color: Colors.white,
                              checkColor: Colors.white,
                            )
                          : Text(
                              "Set Password",
                              style: GoogleFonts.nunito(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: w * 0.045,
                              ),
                            ),
                    ),
                  ),
                  SizedBox(height: h * 0.02),
                  GestureDetector(
                    onTap: authController.isLoading.value
                        ? null
                        : () {
                            authController.isPasswordRecovery.value = false;
                            if (Navigator.of(context).canPop()) {
                              Get.back();
                            } else {
                              Get.offAll(() => const LoginScreen());
                            }
                          },
                    child: Text(
                      "Back",
                      style: GoogleFonts.nunito(
                        color: Colors.teal.shade600,
                        fontWeight: FontWeight.w700,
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
    );
  }
}
