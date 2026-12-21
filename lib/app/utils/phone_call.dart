import 'package:url_launcher/url_launcher.dart';

Future<bool> makePhoneCall(String phoneNumber) async {
  final trimmed = phoneNumber.trim();
  if (trimmed.isEmpty) return false;

  try {
    final Uri callUri = Uri(
      scheme: 'tel',
      path: trimmed,
    );

    final canLaunch = await canLaunchUrl(callUri);
    if (!canLaunch) return false;

    return await launchUrl(
      callUri,
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    return false;
  }
}
