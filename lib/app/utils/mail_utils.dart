import 'package:url_launcher/url_launcher.dart';
import 'package:get/get.dart';
import 'app_snackbar.dart';

class MailUtils {
  static Future<void> openEmail({
    required String toEmail,
    String subject = '',
    String body = '',
  }) async {

    // Manually encode text because Uri(queryParameters) converts spaces to +
    final String encodedSubject = Uri.encodeComponent(subject);
    final String encodedBody = Uri.encodeComponent(body);

    final Uri mailUri = Uri.parse(
      "mailto:$toEmail?subject=$encodedSubject&body=$encodedBody",
    );

    try {
      if (!await launchUrl(mailUri)) {
        AppSnackbar.show(
          "Could Not Open Email",
          "Please open your email app and write to $toEmail.",
          snackPosition: SnackPosition.BOTTOM,
        );
      }
    } catch (_) {
      AppSnackbar.show(
        "Could Not Open Email",
        "Please open your email app and write to $toEmail.",
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }
}
