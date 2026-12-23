import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../core/config/app_config.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  static const String aboutText = '''
ElderCare is designed to make caregiving simpler and more connected for families and caregivers.
The app provides:
 - Consent-based caregiver / care-receiver linking
 - Task & medication reminder coordination
 - Location and Safe Zone check-ins (when enabled and permitted)
 - Secure profile and connection management
 - Best-effort SOS alert notifications and quick emergency dialing

Important Notice:
ElderCare is NOT a medical device and does not diagnose, treat, cure, or prevent any medical condition. Always consult a qualified healthcare professional for medical advice.
Emergency alerts depend on internet, GPS, device battery, and push notification delivery and are NOT a replacement for emergency services. For life-threatening emergencies, call 112 (or your local emergency number) immediately.

Developer: Kartik Kumar
Support & Privacy: work.kartikkumar@gmail.com
''';

  @override
  Widget build(BuildContext context) {
    final w = Get.width;
    final h = Get.height;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    return Scaffold(
      appBar: AppBar(
        title: Text('About ElderCare', style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
        centerTitle: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.black87,
        leading: IconButton(onPressed: () => Get.back(), icon: const Icon(Icons.arrow_back)),
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.symmetric(horizontal: w * 0.06, vertical: h * 0.02),
        child: Column(
          children: [
            Image.asset('assets/images/eldercare_logo.png', height: h * 0.12),
            SizedBox(height: h * 0.02),
            Text('ElderCare', style: GoogleFonts.nunito(fontSize: w * 0.06, fontWeight: FontWeight.w900)),
            SizedBox(height: h * 0.02),
            Text(aboutText, style: GoogleFonts.nunito(fontSize: w * 0.036, height: 1.5)),
            SizedBox(height: h * 0.03),
            Text(
              'Contact: ${AppConfig.supportEmail}',
              style: GoogleFonts.nunito(color: Colors.black54),
            ),
            SizedBox(height: h * 0.02),
          ],
        ),
      ),
    );
  }
}
