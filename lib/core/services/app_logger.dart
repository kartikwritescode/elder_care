import 'package:flutter/foundation.dart';

/// Centralized PII-scrubbing logger (REL-12).
///
/// - In release builds, `debug()` and `info()` are complete no-ops.
/// - `scrub()` redacts emails, JWT/bearer tokens, phone-like sequences,
///   and raw GPS coordinates before writing to Crashlytics or logs.
class AppLogger {
  AppLogger._();

  static final RegExp _emailRe = RegExp(
    r'[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}',
  );
  static final RegExp _jwtRe = RegExp(
    r'eyJ[a-zA-Z0-9_\-]+\.[a-zA-Z0-9_\-]+\.[a-zA-Z0-9_\-]+',
  );
  static final RegExp _coordPairRe = RegExp(
    r'-?\d{1,3}\.\d{3,}\s*,\s*-?\d{1,3}\.\d{3,}',
  );
  static final RegExp _phoneRe = RegExp(
    r'(?<!\w)\+?\d[\d\s\-]{8,14}\d(?!\w)',
  );

  static String scrub(String input) {
    return input
        .replaceAll(_jwtRe, '[REDACTED_JWT]')
        .replaceAll(_emailRe, '[REDACTED_EMAIL]')
        .replaceAll(_coordPairRe, '[REDACTED_COORDS]')
        .replaceAll(_phoneRe, '[REDACTED_PHONE]');
  }

  /// Installs a safe release-mode `debugPrint` override so legacy calls
  /// across the codebase cannot leak user data into Android logcat.
  static void installReleaseDebugPrintGuard() {
    if (kReleaseMode) {
      debugPrint = (String? message, {int? wrapWidth}) {};
    }
  }

  static void debug(String tag, String message) {
    if (kDebugMode) {
      debugPrint('[$tag] $message');
    }
  }

  static void info(String tag, String message) {
    if (kDebugMode) {
      debugPrint('[$tag] $message');
    }
  }

  static void warn(String tag, String message) {
    final safe = scrub(message);
    if (kDebugMode) {
      debugPrint('[$tag][WARN] $safe');
    }
  }

  static void error(
    String tag,
    String message, [
    Object? error,
    StackTrace? stack,
  ]) {
    final safe = scrub(message);
    if (kDebugMode) {
      final detail = error != null ? ': ${scrub(error.toString())}' : '';
      debugPrint('[$tag][ERROR] $safe$detail');
      if (stack != null) {
        debugPrint(stack.toString());
      }
    }
  }
}
