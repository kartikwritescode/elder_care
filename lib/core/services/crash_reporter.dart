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
          final scrubbed = formatScrubbedFlutterError(details);
          unawaited(
            crashlytics.recordError(
              scrubbed.error,
              details.stack,
              reason: scrubbed.reason,
              fatal: true,
            ),
          );
        } else {
          FlutterError.presentError(details);
        }
      };

      PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
        handlePlatformError(error, stack);
        return true;
      };

      _initialized = true;
    } catch (e) {
      AppLogger.warn('CrashReporter', 'Init skipped: ${e.runtimeType}');
    }
  }

  /// Scrubs PII from [FlutterErrorDetails] before forwarding to Crashlytics.
  @visibleForTesting
  static ({String error, String? reason}) formatScrubbedFlutterError(
    FlutterErrorDetails details,
  ) {
    final safeError = AppLogger.scrub(details.exceptionAsString());
    final ctx = details.context?.toDescription();
    final safeReason = (ctx != null && ctx.isNotEmpty) ? AppLogger.scrub(ctx) : null;
    return (error: safeError, reason: safeReason);
  }

  /// Handles uncaught platform errors while preserving full diagnostics in debug
  /// builds and forwarding scrubbed errors to Crashlytics in release builds.
  @visibleForTesting
  static void handlePlatformError(
    Object error,
    StackTrace stack, {
    bool isRelease = kReleaseMode,
    void Function(Object error, StackTrace stack)? releaseReporter,
    void Function(String formatted)? debugReporter,
  }) {
    if (isRelease) {
      if (releaseReporter != null) {
        releaseReporter(error, stack);
      } else if (_initialized && !kIsWeb) {
        unawaited(
          FirebaseCrashlytics.instance.recordError(
            AppLogger.scrub(error.toString()),
            stack,
            fatal: true,
          ),
        );
      }
    } else {
      final safeError = AppLogger.scrub(error.toString());
      final formatted =
          '[CrashReporter][ERROR] Uncaught platform error (${error.runtimeType}): $safeError\n$stack';
      if (debugReporter != null) {
        debugReporter(formatted);
      } else {
        AppLogger.error(
          'CrashReporter',
          'Uncaught platform error (${error.runtimeType})',
          error,
          stack,
        );
      }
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
        AppLogger.scrub(error.toString()),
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
