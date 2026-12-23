import 'dart:async';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'app_logger.dart';

/// Privacy-safe wrapper around Firebase Crashlytics (REL-12).
///
/// - Disabled automatically in web and debug builds.
/// - Never attaches emails, names, phone numbers, or GPS coordinates.
/// - Uses opaque UUIDs only via [setUserId].
class CrashReporter {
  CrashReporter._();

  static bool _initialized = false;

  static Future<void> init() async {
    if (_initialized || kIsWeb) return;
    try {
      final crashlytics = FirebaseCrashlytics.instance;
      await crashlytics.setCrashlyticsCollectionEnabled(kReleaseMode);

      FlutterError.onError = (FlutterErrorDetails details) {
        if (kReleaseMode) {
          crashlytics.recordFlutterFatalError(details);
        } else {
          FlutterError.presentError(details);
        }
      };

      PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
        if (kReleaseMode) {
          unawaited(crashlytics.recordError(error, stack, fatal: true));
        } else {
          AppLogger.error('CrashReporter', 'Uncaught platform error', error);
        }
        return true;
      };

      _initialized = true;
    } catch (e) {
      AppLogger.warn('CrashReporter', 'Init skipped: ${e.runtimeType}');
    }
  }

  static Future<void> setUserId(String? opaqueUserId) async {
    if (!_initialized || kIsWeb) return;
    try {
      await FirebaseCrashlytics.instance.setUserIdentifier(opaqueUserId ?? '');
    } catch (_) {}
  }

  static Future<void> recordNonFatal(
    Object error,
    StackTrace? stack, {
    String? reason,
  }) async {
    if (!_initialized || kIsWeb) return;
    try {
      await FirebaseCrashlytics.instance.recordError(
        error,
        stack,
        reason: reason != null ? AppLogger.scrub(reason) : null,
        fatal: false,
      );
    } catch (_) {}
  }

  static void logBreadcrumb(String message) {
    if (!_initialized || kIsWeb) return;
    try {
      FirebaseCrashlytics.instance.log(AppLogger.scrub(message));
    } catch (_) {}
  }
}
