import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../controllers/auth_controller.dart';

class ForgotPasswordEmailScreen extends StatefulWidget {
  const ForgotPasswordEmailScreen({super.key});

  @override
  State<ForgotPasswordEmailScreen> createState() =>
      _ForgotPasswordEmailScreenState();
}

class _ForgotPasswordEmailScreenState extends State<ForgotPasswordEmailScreen> {
  final AuthController authController = Get.find<AuthController>();
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController emailController;

  @override
  void initState() {
    super.initState();
    emailController = TextEditingController();
  }

  @override
  void dispose() {
    emailController.dispose();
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
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(horizontal: w * 0.08),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        "Reset Password",
                        style: GoogleFonts.nunito(
                          fontSize: w * 0.08,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      SizedBox(height: h * 0.01),
                      Text(
                        "Enter your email and we’ll send you a reset link.",
                        style: GoogleFonts.nunito(
                          fontSize: w * 0.042,
                          color: Colors.black54,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      SizedBox(height: h * 0.06),
                      TextFormField(
                        controller: emailController,
                        maxLength: 254,
                        keyboardType: TextInputType.emailAddress,
                        validator: (value) {
                          if (value == null || value.trim().isEmpty) {
                            return 'Please enter your email';
                          }
                          if (!AuthController.isValidEmail(value)) {
                            return 'Please enter a valid email';
                          }
                          return null;
                        },
                        decoration: InputDecoration(
                          hintText: "Email",
                          counterText: "",
                          prefixIcon: Icon(
                            Icons.email_outlined,
                            color: Colors.teal.shade400,
                          ),
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide:
                                BorderSide(color: Colors.teal.shade400, width: 2),
                          ),
                        ),
                      ),
                      SizedBox(height: h * 0.06),
                      ElevatedButton(
                        onPressed: authController.isLoading.value
                            ? null
                            : () async {
                                if (_formKey.currentState!.validate()) {
                                  await authController.resetPassword(
                                    emailController.text.trim(),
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
                                "Send Reset Link",
                                style: GoogleFonts.nunito(
                                  color: Colors.white,
                                  fontSize: w * 0.045,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                      ),
                      SizedBox(height: h * 0.03),
                      GestureDetector(
                        onTap: authController.isLoading.value
                            ? null
                            : () => Get.back(),
                        child: Text(
                          "Back to Login",
                          style: GoogleFonts.nunito(
                            color: Colors.teal.shade600,
                            fontWeight: FontWeight.w700,
                            fontSize: w * 0.04,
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
