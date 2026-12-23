import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lottie/lottie.dart';

import '../controllers/carereceiver_dashboard_controller.dart';

class MoodDialog {
  static void show(BuildContext context) {
    final controller = Get.find<ReceiverDashboardController>();
    bool isClosing = false;

    Get.generalDialog(
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black.withValues(alpha: 0.45),
      transitionDuration: const Duration(milliseconds: 320),
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final fadeCurve = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        final scaleAnimation = Tween<double>(begin: 0.94, end: 1.0).animate(
          fadeCurve,
        );
        return FadeTransition(
          opacity: fadeCurve,
          child: ScaleTransition(
            scale: scaleAnimation,
            child: child,
          ),
        );
      },
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        return MoodDialogContent(
          moodOptions: controller.moodOptions,
          selectedMood: controller.selectedMood,
          isSubmitting: controller.isSubmittingMood,
          onSubmit: controller.submitMood,
          onClose: () {
            if (isClosing) return;
            final route = ModalRoute.of(dialogContext);
            if (route != null && route.isActive && route.isCurrent) {
              isClosing = true;
              Navigator.of(dialogContext).pop();
            }
          },
        );
      },
    );
  }
}

class MoodDialogContent extends StatefulWidget {
  final List<Map<String, String>> moodOptions;
  final RxString selectedMood;
  final RxBool isSubmitting;
  final Future<void> Function(String mood) onSubmit;
  final VoidCallback onClose;
  final bool showAnimation;
  final Duration closeDelay;

  const MoodDialogContent({
    super.key,
    required this.moodOptions,
    required this.selectedMood,
    required this.isSubmitting,
    required this.onSubmit,
    required this.onClose,
    this.showAnimation = true,
    this.closeDelay = const Duration(milliseconds: 180),
  });

  @override
  State<MoodDialogContent> createState() => _MoodDialogContentState();
}

class _MoodDialogContentState extends State<MoodDialogContent> {
  bool _localSubmitting = false;
  String? _tappedMood;
  Timer? _closeTimer;

  @override
  void dispose() {
    _closeTimer?.cancel();
    super.dispose();
  }

  void _handleClose() {
    _closeTimer?.cancel();
    widget.onClose();
  }

  void _handleTap(String moodKey) {
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    if (_localSubmitting || widget.isSubmitting.value) return;

    setState(() {
      _localSubmitting = true;
      _tappedMood = moodKey;
    });

    // Brief visual confirmation before smoothly fading the dialog away,
    // without blocking dismissal on network or notification latency.
    _closeTimer?.cancel();
    _closeTimer = Timer(widget.closeDelay, () {
      if (mounted) {
        widget.onClose();
      }
    });

    Future<void>.sync(() => widget.onSubmit(moodKey)).catchError((Object e) {
      debugPrint('⚠️ Mood submit error: $e');
    }).whenComplete(() {
      if (mounted) {
        setState(() => _localSubmitting = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final w = size.width;
    final h = size.height;

    return Center(
      child: Material(
        color: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: h * 0.9),
          child: Container(
            width: w * 0.8,
            padding: EdgeInsets.symmetric(
              horizontal: w * 0.055,
              vertical: h * 0.028,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(26),
              color: const Color(0xFFF9FCFB),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.14),
                  blurRadius: 26,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Stack(
              children: [
                SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      /// LOTTIE SPACE (KEPT)
                      if (widget.showAnimation)
                        ExcludeSemantics(
                          child: ClipRect(
                            child: SizedBox(
                              height: h * 0.15,
                              width: w * 0.5,
                              child: Transform.scale(
                                scale: 1,
                                child: Lottie.asset(
                                  'assets/lottie/Happy_Dog.json',
                                  repeat: true,
                                  fit: BoxFit.contain,
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        const SizedBox(height: 16),

                      Semantics(
                        header: true,
                        child: Text(
                          "Just checking in with you",
                          textAlign: TextAlign.center,
                          style: GoogleFonts.nunito(
                            fontSize: w * 0.048,
                            fontWeight: FontWeight.w800,
                            color: const Color(0xFF2F5D58),
                          ),
                        ),
                      ),

                      SizedBox(height: h * 0.006),

                      Text(
                        "How are you feeling right now?",
                        textAlign: TextAlign.center,
                        style: GoogleFonts.nunito(
                          fontSize: w * 0.034,
                          color: Colors.black54,
                        ),
                      ),

                      SizedBox(height: h * 0.028),

                      Obx(
                        () {
                          final busy =
                              _localSubmitting || widget.isSubmitting.value;
                          final showDim = busy && _tappedMood == null;
                          return AbsorbPointer(
                            absorbing: busy,
                            child: Opacity(
                              opacity: showDim ? 0.6 : 1.0,
                              child: Wrap(
                                alignment: WrapAlignment.center,
                                spacing: w * 0.032,
                                runSpacing: h * 0.02,
                                children: widget.moodOptions.map((mood) {
                                  final key = mood['key']!;
                                  final emoji = mood['emoji']!;
                                  final isSelected =
                                      (_tappedMood ?? widget.selectedMood.value) ==
                                          key;

                                  return Semantics(
                                    button: true,
                                    selected: isSelected,
                                    label:
                                        'Mood: ${key.replaceAll('_', ' ')}',
                                    excludeSemantics: true,
                                    onTap: () => _handleTap(key),
                                    child: GestureDetector(
                                      onTap: () => _handleTap(key),
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 220),
                                        curve: Curves.easeOutBack,
                                        padding: EdgeInsets.all(w * 0.04),
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: isSelected
                                              ? const Color(0xFFE6F3EF)
                                              : Colors.white,
                                          boxShadow: [
                                            BoxShadow(
                                              color: Colors.black.withValues(
                                                alpha: isSelected ? 0.18 : 0.1,
                                              ),
                                              blurRadius: 12,
                                              offset: const Offset(0, 6),
                                            ),
                                          ],
                                        ),
                                        child: AnimatedScale(
                                          scale: isSelected ? 1.1 : 1.0,
                                          duration:
                                              const Duration(milliseconds: 180),
                                          curve: Curves.easeOutBack,
                                          child: Text(
                                            emoji,
                                            style:
                                                TextStyle(fontSize: w * 0.088),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          );
                        },
                      ),

                      SizedBox(height: h * 0.026),

                      FittedBox(
                        child: Text(
                          "This helps your caregiver understand you better",
                          textAlign: TextAlign.center,
                          style: GoogleFonts.nunito(
                            fontSize: w * 0.03,
                            color: Colors.black45,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  top: 0,
                  right: 0,
                  child: IconButton(
                    tooltip: 'Close',
                    icon: const Icon(Icons.close, color: Colors.black45),
                    onPressed: _handleClose,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
