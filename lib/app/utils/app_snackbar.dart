import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';

/// Safe, overlay-independent feedback helper for ElderCare.
///
/// On Flutter 3.38+ with GetX 4.7.2, `Get.snackbar` throws an uncaught async
/// `FlutterError: No Overlay widget found` because `Get.overlayContext` resolves
/// to `_Theater` (which sits above `_RenderTheaterMarker`). Routing feedback
/// through `ScaffoldMessenger` prevents silent crashes and guarantees visible
/// messages across every screen and controller.
class AppSnackbar {
  AppSnackbar._();

  /// Attached to `GetMaterialApp.scaffoldMessengerKey` so controllers can show
  /// feedback without needing a widget [BuildContext].
  static final GlobalKey<ScaffoldMessengerState> messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  /// Resolves the best available [ScaffoldMessengerState], checking the explicit
  /// [context] first, then [messengerKey], then `Get.context`.
  static ScaffoldMessengerState? _resolveMessenger(BuildContext? context) {
    if (context != null && context.mounted) {
      final fromCtx = ScaffoldMessenger.maybeOf(context);
      if (fromCtx != null) return fromCtx;
    }
    final fromKey = messengerKey.currentState;
    if (fromKey != null && fromKey.mounted) return fromKey;
    final getCtx = Get.context;
    if (getCtx != null && getCtx.mounted) {
      final fromGet = ScaffoldMessenger.maybeOf(getCtx);
      if (fromGet != null) return fromGet;
    }
    return null;
  }

  /// Shows a floating snackbar safely without throwing when no [Overlay] or
  /// [ScaffoldMessenger] is available.
  static void show(
    String title,
    String message, {
    BuildContext? context,
    Color? backgroundColor,
    Color? colorText,
    SnackPosition snackPosition = SnackPosition.BOTTOM,
    Duration? duration = const Duration(seconds: 3),
    Widget? icon,
    SnackBarAction? action,
    EdgeInsetsGeometry? margin,
    double borderRadius = 14,
  }) {
    final trimmedTitle = title.trim();
    final trimmedMessage = message.trim();
    if (trimmedTitle.isEmpty && trimmedMessage.isEmpty) return;

    void dispatch() {
      try {
        final messenger = _resolveMessenger(context);
        if (messenger != null) {
          final bg = backgroundColor ?? const Color(0xFF323232);
          final fg = colorText ??
              (bg.computeLuminance() > 0.5
                  ? const Color(0xFF1A1A1A)
                  : Colors.white);

          messenger.hideCurrentSnackBar();
          messenger.showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              backgroundColor: bg,
              duration: duration ?? const Duration(seconds: 3),
              margin: margin ??
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(borderRadius),
              ),
              action: action,
              content: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (icon != null) ...[
                    icon,
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (trimmedTitle.isNotEmpty)
                          Text(
                            trimmedTitle,
                            style: TextStyle(
                              color: fg,
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                            ),
                          ),
                        if (trimmedTitle.isNotEmpty &&
                            trimmedMessage.isNotEmpty)
                          const SizedBox(height: 2),
                        if (trimmedMessage.isNotEmpty)
                          Text(
                            trimmedMessage,
                            style: TextStyle(
                              color: fg,
                              fontWeight: FontWeight.w500,
                              fontSize: 13.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
          return;
        }

        // Only fall back to Get.snackbar if Get.overlayContext truly has an
        // Overlay ancestor (guards against Flutter 3.38 `_Theater` crash).
        final overlayCtx = Get.overlayContext;
        if (overlayCtx != null &&
            overlayCtx.mounted &&
            Overlay.maybeOf(overlayCtx) != null) {
          Get.snackbar(
            title,
            message,
            backgroundColor: backgroundColor,
            colorText: colorText,
            snackPosition: snackPosition,
            duration: duration,
          );
          return;
        }

        if (kDebugMode) {
          debugPrint(
            '[AppSnackbar] Dropped (no messenger/overlay): $title — $message',
          );
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[AppSnackbar] Suppressed snackbar error: $e');
        }
      }
    }

    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => dispatch());
    } else {
      dispatch();
    }
  }
}
