import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:lottie/lottie.dart';

import '../controllers/carereceiver_dashboard_controller.dart';

class MoodDialog {
  static void show(BuildContext context) {
    final controller = Get.find<ReceiverDashboardController>();

    Get.dialog(
      MoodDialogContent(
        moodOptions: controller.moodOptions,
        selectedMood: controller.selectedMood,
        isSubmitting: controller.isSubmittingMood,
        onSubmit: controller.submitMood,
        onClose: () {
          if (Get.isDialogOpen == true) {
            Get.back();
          }
        },
      ),
      barrierDismissible: true,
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

  const MoodDialogContent({
    super.key,
    required this.moodOptions,
    required this.selectedMood,
    required this.isSubmitting,
    required this.onSubmit,
    required this.onClose,
    this.showAnimation = true,
  });

  @override
  State<MoodDialogContent> createState() => _MoodDialogContentState();
}

class _MoodDialogContentState extends State<MoodDialogContent> {
  bool _localSubmitting = false;

  Future<void> _handleTap(String moodKey) async {
    if (_localSubmitting || widget.isSubmitting.value) return;
    setState(() => _localSubmitting = true);
    try {
      await widget.onSubmit(moodKey);
    } finally {
      if (mounted) {
        setState(() => _localSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final w = size.width;
    final h = size.height;

    return Center(
      child: Material(
        color: Colors.transparent,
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
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  /// LOTTIE SPACE (KEPT)
                  if (widget.showAnimation)
                    ClipRect(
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
                    )
                  else
                    const SizedBox(height: 16),

                  Text(
                    "Just checking in with you",
                    textAlign: TextAlign.center,
                    style: GoogleFonts.nunito(
                      fontSize: w * 0.048,
                      fontWeight: FontWeight.w800,
                      color: const Color(0xFF2F5D58),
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
                      final busy = _localSubmitting || widget.isSubmitting.value;
                      return AbsorbPointer(
                        absorbing: busy,
                        child: Opacity(
                          opacity: busy ? 0.6 : 1.0,
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: w * 0.032,
                            runSpacing: h * 0.02,
                            children: widget.moodOptions.map((mood) {
                              final key = mood['key']!;
                              final emoji = mood['emoji']!;
                              final isSelected =
                                  widget.selectedMood.value == key;

                              return Semantics(
                                button: true,
                                selected: isSelected,
                                label:
                                    'Mood: ${key.replaceAll('_', ' ')}',
                                child: GestureDetector(
                                  onTap: () => _handleTap(key),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 220),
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
                                      child: ExcludeSemantics(
                                        child: Text(
                                          emoji,
                                          style: TextStyle(fontSize: w * 0.088),
                                        ),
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
              Positioned(
                top: 0,
                right: 0,
                child: IconButton(
                  tooltip: 'Close',
                  icon: const Icon(Icons.close, color: Colors.black45),
                  onPressed: widget.onClose,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
