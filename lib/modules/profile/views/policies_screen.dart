import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../app/utils/app_snackbar.dart';
import '../../../core/config/app_config.dart';

class PoliciesScreen extends StatelessWidget {
  const PoliciesScreen({super.key});

  static const double headingSize = 18;

  Future<void> _openExternalUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      AppSnackbar.show(
        'Could not open link',
        'Please visit $url in your browser.',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = Get.width;
    final h = Get.height;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    return Scaffold(
      appBar: AppBar(
        title: Text('Policies', style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
        centerTitle: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.black87,
        systemOverlayStyle: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
        leading: IconButton(onPressed: () => Get.back(), icon: const Icon(Icons.arrow_back)),
      ),
      body: Container(
        padding: EdgeInsets.symmetric(horizontal: w * 0.06, vertical: h * 0.02),
        child: SingleChildScrollView(
          child: Column(
            children: [
              _policyCard(
                title: 'Privacy Policy',
                summary:
                    'What data ElderCare collects (location, Health Connect steps, SOS, tasks, chat), how it is shared, and your rights.',
                content: _privacyPolicyText(),
                externalUrl: AppConfig.privacyPolicyUrl,
                w: w,
                h: h,
              ),
              SizedBox(height: h * 0.02),
              _policyCard(
                title: 'Terms & Medical Disclaimer',
                summary:
                    'ElderCare is not a medical device or emergency service. Call ${AppConfig.emergencyNumber} for emergencies.',
                content: _termsText(),
                w: w,
                h: h,
              ),
              SizedBox(height: h * 0.02),
              _policyCard(
                title: 'Data Deletion & Security',
                summary:
                    'How we protect data and how to pause sharing or permanently delete your account.',
                content: _dataHandlingText(),
                externalUrl: AppConfig.dataDeletionUrl,
                w: w,
                h: h,
              ),
              SizedBox(height: h * 0.03),
              Text(
                'Grievance Officer & Support: ${AppConfig.supportEmail}\nResponse target: within 30 days (max 90 days under DPDP Rules).',
                style: GoogleFonts.nunito(fontSize: w * 0.034, color: Colors.black54),
                textAlign: TextAlign.center,
              ),
              SizedBox(height: h * 0.04),
            ],
          ),
        ),
      ),
    );
  }

  Widget _policyCard({
    required String title,
    required String summary,
    required String content,
    String? externalUrl,
    required double w,
    required double h,
  }) {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(w * 0.04)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: w * 0.04, vertical: h * 0.02),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: GoogleFonts.nunito(fontSize: w * 0.044, fontWeight: FontWeight.w900)),
          SizedBox(height: h * 0.01),
          Text(summary, style: GoogleFonts.nunito(fontSize: w * 0.036, color: Colors.black54)),
          SizedBox(height: h * 0.01),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (externalUrl != null)
                TextButton(
                  onPressed: () => _openExternalUrl(externalUrl),
                  child: Text('Open web version', style: GoogleFonts.nunito(fontWeight: FontWeight.w700)),
                ),
              TextButton(
                onPressed: () => _openFullPolicy(title, content),
                child: Text('Read policy', style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
              ),
            ],
          )
        ]),
      ),
    );
  }

  void _openFullPolicy(String title, String content) {
    Get.to(() => FullPolicyPage(title: title, content: content));
  }

  String _privacyPolicyText() {
    return '''
Privacy Policy — ElderCare
Effective Date: 21 December 2026 (Notice Version: 2026-12-21-v1)

1. Data We Collect
- Account & profile: name, email, phone, role, Care ID, user ID, OAuth profile (if using Google/Facebook Login).
- Profile photo: uploaded via Cloudinary (signed server-side) or default DiceBear avatar seeded with your opaque user ID.
- Location & Safe Zones: precise GPS coordinates and geofence transitions (including in the background when you grant "All the time" permission and consent).
- Health Connect (READ_STEPS): daily step counts only. Never used for ads, marketing, insurance, credit, or employment decisions.
- Caregiving data: SOS alerts, mood check-ins, device battery/online status, tasks, medication reminders, events, and 1:1 chat messages.
- Technical data: FCM push token and PII-free crash diagnostics (Firebase Crashlytics, retained 90 days).

2. Service Providers (Processors)
We do not sell personal data. Data is processed solely to provide ElderCare via:
- Supabase (Auth, database, Realtime, Edge Functions)
- Google Firebase (Cloud Messaging & Crashlytics)
- Google Maps Platform (map rendering)
- Cloudinary (profile images)
- DiceBear (default avatar generation)
- Google / Meta OAuth (optional sign-in)

3. Your Controls & Rights
- Pause or resume location sharing anytime from the Care Receiver dashboard.
- Revoke caregiver links anytime under Profile -> Linked Users.
- Permanently delete your account under Profile -> Help & Support -> Delete Account or via our web deletion page: ${AppConfig.dataDeletionUrl}
- Contact our Grievance Officer at ${AppConfig.supportEmail} for access, correction, erasure, or complaints (response within 30 days, max 90 days).
- You may also escalate unresolved complaints to the Data Protection Board of India (DPDP Act, 2023).
''';
  }

  String _termsText() {
    return '''
Terms & Conditions & Medical Disclaimer — ElderCare

1. Not a Medical Device
ElderCare is not a medical device and does not diagnose, treat, cure, or prevent any medical condition. Always consult a qualified healthcare professional for medical advice, diagnosis, or treatment.

2. Emergency & Reliability Notice
SOS, Safe Zone, and medication alerts depend on GPS accuracy, mobile internet, battery life, Android OS permissions, and third-party push notifications. Delivery is best-effort and is NOT guaranteed. For life-threatening emergencies in India, call ${AppConfig.emergencyNumber} (or your local emergency number) immediately.

3. Care Receiver Consent
Tracking and sharing may only be enabled with the informed consent of the care receiver (or their lawful guardian where required by law).

4. Accounts
You are responsible for keeping your sign-in credentials secure and linking only trusted caregivers/care receivers.
''';
  }

  String _dataHandlingText() {
    return '''
Data Deletion & Security — ElderCare

1. Security Safeguards
- All network traffic uses HTTPS/TLS encryption in transit.
- Background authentication tokens are stored in Android EncryptedSharedPreferences.
- Database access uses Row-Level Security (RLS) scoped strictly to linked caregivers and receivers.
- Profile images use short-lived server-signed requests.

2. Account Deletion
Deleting your account (in-app under Profile -> Help & Support -> Delete Account, or online at ${AppConfig.dataDeletionUrl}) permanently removes your auth user, profile, care links, locations, geofences, tasks, events, mood/step logs, SOS alerts, messages, FCM token, and hosted Cloudinary avatars.

3. Retention
- Live account data is retained until you delete it.
- Crashlytics diagnostics expire after 90 days.
- Encrypted database backups expire on a rolling 7-30 day schedule.
- Security audit logs may be retained up to 1 year where required by law.

4. Incident & Breach Response
In the event of a personal data breach, affected users and the Data Protection Board of India will be notified in accordance with applicable law.
''';
  }
}

class FullPolicyPage extends StatelessWidget {
  final String title;
  final String content;
  const FullPolicyPage({super.key, required this.title, required this.content});

  @override
  Widget build(BuildContext context) {
    final w = Get.width;
    final h = Get.height;
    return Scaffold(
      appBar: AppBar(
        title: Text(title, style: GoogleFonts.nunito(fontWeight: FontWeight.w800)),
        centerTitle: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.black87,
        leading: IconButton(onPressed: () => Get.back(), icon: const Icon(Icons.arrow_back)),
      ),
      body: Container(
        padding: EdgeInsets.symmetric(horizontal: w * 0.06, vertical: h * 0.02),
        child: SingleChildScrollView(
          child: Text(content, style: GoogleFonts.nunito(fontSize: w * 0.036, height: 1.5)),
        ),
      ),
    );
  }
}
