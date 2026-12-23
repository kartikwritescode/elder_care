import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';

/// Shared plain-language error formatting and TalkBack announcements so older
/// users never see raw Dart/PostgREST/HTTP exceptions and critical alerts are
/// spoken aloud.
class UserErrorMessages {
  static String friendlyError(
    Object error, {
    required String fallback,
  }) {
    final lower = error.toString().toLowerCase();
    if (lower.contains('timeout') || lower.contains('timed out')) {
      return 'The connection took too long. Please check your internet and try again.';
    }
    if (lower.contains('socketexception') ||
        lower.contains('failed host lookup') ||
        lower.contains('network') ||
        lower.contains('connection')) {
      return 'No internet connection. Please connect to Wi-Fi or mobile data and try again.';
    }
    if (lower.contains('429') || lower.contains('rate limit')) {
      return 'Too many tries. Please wait a minute and try again.';
    }
    if (lower.contains('expired')) {
      return 'This code or link has expired. Please request a new one.';
    }
    if (lower.contains('invalid') && lower.contains('code')) {
      return 'That code is not valid. Please check the characters and try again.';
    }
    if (lower.contains('unauthorized') ||
        lower.contains('jwt') ||
        lower.contains('not authenticated') ||
        lower.contains('401')) {
      return 'Your session ended. Please sign in again.';
    }
    return fallback;
  }

  /// Safely announces important state changes or alerts to TalkBack / VoiceOver.
  static void announce(BuildContext? context, String message) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return;
    try {
      final view = context != null
          ? View.maybeOf(context)
          : WidgetsBinding.instance.platformDispatcher.implicitView;
      final textDirection = context != null
          ? Directionality.maybeOf(context) ?? TextDirection.ltr
          : TextDirection.ltr;
      if (view != null) {
        unawaited(
          SemanticsService.sendAnnouncement(view, trimmed, textDirection),
        );
      }
    } catch (_) {
      // Never break user flow if accessibility service is unavailable.
    }
  }
}
