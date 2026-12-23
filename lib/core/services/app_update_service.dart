import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/app_config.dart';
import 'app_logger.dart';

enum AppUpdateRequirement { none, recommended, required, maintenance }

class AppUpdateDecision {
  final AppUpdateRequirement requirement;
  final String? message;
  const AppUpdateDecision(this.requirement, {this.message});
}

/// Checks `public.app_config` for forced updates & maintenance banners (REL-16).
class AppUpdateService {
  AppUpdateService._();

  /// Pure evaluation helper (unit-testable without Supabase or BuildContext).
  static AppUpdateDecision evaluateConfig({
    required int currentBuild,
    required Map<String, dynamic> row,
  }) {
    if (row['maintenance_mode'] == true) {
      final msg = row['maintenance_message']?.toString().trim();
      return AppUpdateDecision(
        AppUpdateRequirement.maintenance,
        message: (msg != null && msg.isNotEmpty)
            ? msg
            : 'ElderCare is undergoing brief maintenance. For emergencies, call ${AppConfig.emergencyNumber}.',
      );
    }

    final minBuild = (row['min_supported_build'] as num?)?.toInt() ?? 1;
    final latestBuild = (row['latest_build'] as num?)?.toInt() ?? 1;

    if (currentBuild < minBuild) {
      return const AppUpdateDecision(
        AppUpdateRequirement.required,
        message:
            'A critical update is required to keep ElderCare working safely. Please update from Google Play.',
      );
    }

    if (currentBuild < latestBuild) {
      return const AppUpdateDecision(
        AppUpdateRequirement.recommended,
        message:
            'A newer version of ElderCare is available on Google Play with improvements and fixes.',
      );
    }

    return const AppUpdateDecision(AppUpdateRequirement.none);
  }

  /// Queries `app_config` and presents a dialog if update/maintenance applies.
  /// Returns `true` if the app must block further navigation.
  static Future<bool> checkAndPromptIfNeeded() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final currentBuild = int.tryParse(info.buildNumber) ?? 1;
      final row = await Supabase.instance.client
          .from('app_config')
          .select()
          .eq('id', 'android')
          .maybeSingle()
          .timeout(const Duration(seconds: 5));

      if (row == null) return false;

      final decision = evaluateConfig(currentBuild: currentBuild, row: row);
      if (decision.requirement == AppUpdateRequirement.none) return false;
      if (Get.context == null) return decision.requirement != AppUpdateRequirement.recommended;

      final isBlocking = decision.requirement == AppUpdateRequirement.required ||
          decision.requirement == AppUpdateRequirement.maintenance;

      await Get.dialog<void>(
        PopScope(
          canPop: !isBlocking,
          child: AlertDialog(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
            title: Text(
              decision.requirement == AppUpdateRequirement.maintenance
                  ? 'Maintenance in Progress'
                  : (decision.requirement == AppUpdateRequirement.required
                      ? 'Update Required'
                      : 'Update Available'),
            ),
            content: Text(decision.message ?? ''),
            actions: [
              if (!isBlocking)
                TextButton(
                  onPressed: () => Get.back(),
                  child: const Text('Later'),
                ),
              if (decision.requirement != AppUpdateRequirement.maintenance)
                ElevatedButton(
                  onPressed: () async {
                    final uri = Uri.tryParse(AppConfig.playStoreUrl);
                    if (uri != null) {
                      try {
                        await launchUrl(uri, mode: LaunchMode.externalApplication);
                      } catch (_) {}
                    }
                  },
                  child: const Text('Update Now'),
                ),
            ],
          ),
        ),
        barrierDismissible: !isBlocking,
      );

      return isBlocking;
    } catch (e) {
      // Fail open so transient network outages never lock out elders.
      AppLogger.warn('AppUpdateService', 'Config check skipped: ${e.runtimeType}');
      return false;
    }
  }
}
