import 'dart:async';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../dashboard/controllers/nav_controller.dart';

class ContextStripItem {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback? onTap;

  ContextStripItem({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.onTap,
  });
}

class ContextStrip extends StatefulWidget {
  final List<ContextStripItem> items;

  const ContextStrip({
    super.key,
    required this.items,
  });

  @override
  State<ContextStrip> createState() => _ContextStripState();
}

class _ContextStripState extends State<ContextStrip>
    with WidgetsBindingObserver {
  final PageController _pageController = PageController();
  int _currentIndex = 0;
  Timer? _timer;
  Worker? _tabWorker;
  bool _isAppResumed = true;
  bool _isTabVisible = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null) {
      _isAppResumed = state == AppLifecycleState.resumed;
    }

    if (Get.isRegistered<NavController>()) {
      final nav = Get.find<NavController>();
      _isTabVisible = nav.selectedIndex.value == 0;
      _tabWorker = ever<int>(nav.selectedIndex, (index) {
        _isTabVisible = index == 0;
        _updateTimerState();
      });
    }

    _updateTimerState();
  }

  @override
  void didUpdateWidget(covariant ContextStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      if (_currentIndex >= widget.items.length) {
        _currentIndex = 0;
      }
      _updateTimerState();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isAppResumed = state == AppLifecycleState.resumed;
    _updateTimerState();
  }

  void _updateTimerState() {
    final shouldRun =
        mounted && widget.items.length > 1 && _isAppResumed && _isTabVisible;
    if (shouldRun) {
      _startTimer();
    } else {
      _stopTimer();
    }
  }

  void _startTimer() {
    if (_timer != null && _timer!.isActive) return;
    _timer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted || !_pageController.hasClients || widget.items.length <= 1) {
        return;
      }
      // Do not auto-advance while TalkBack / screen reader navigation is active.
      if (MediaQuery.accessibleNavigationOf(context)) {
        return;
      }

      _currentIndex = (_currentIndex + 1) % widget.items.length;
      _pageController.animateToPage(
        _currentIndex,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOut,
      );
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabWorker?.dispose();
    _stopTimer();
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.2);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 86 * scale,
          child: PageView.builder(
            controller: _pageController,
            itemCount: widget.items.length,
            onPageChanged: (index) {
              setState(() => _currentIndex = index);
            },
            itemBuilder: (context, index) {
              final item = widget.items[index];
              return _ContextCard(item: item);
            },
          ),
        ),

        const SizedBox(height: 10),

        /// Navigation dots (centered, dynamic)
        if (widget.items.length > 1)
          ExcludeSemantics(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(
                widget.items.length,
                (index) => AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  width: _currentIndex == index ? 10 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: _currentIndex == index
                        ? Colors.teal
                        : Colors.teal.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
class _ContextCard extends StatelessWidget {
  final ContextStripItem item;

  const _ContextCard({required this.item});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: GestureDetector(
        onTap: item.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 500),
          curve: Curves.easeInOut,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: LinearGradient(
              colors: [
                item.color.withValues(alpha: 0.10),
                item.color.withValues(alpha: 0.04),
              ],
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
            ),
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 12,
          ),
          child: Row(
            children: [
              Icon(
                item.icon,
                color: item.color,
                size: 26,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
