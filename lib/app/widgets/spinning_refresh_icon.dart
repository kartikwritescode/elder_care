import 'dart:math' as math;
import 'package:flutter/material.dart';

/// A refresh icon that rotates smoothly while [isSpinning] is true and
/// completes its current turn cleanly when [isSpinning] becomes false.
class SpinningRefreshIcon extends StatefulWidget {
  final bool isSpinning;
  final IconData icon;
  final double size;
  final Color color;
  final Duration duration;

  const SpinningRefreshIcon({
    super.key,
    required this.isSpinning,
    this.icon = Icons.refresh_rounded,
    this.size = 22,
    this.color = const Color(0xFF7AB7A7),
    this.duration = const Duration(milliseconds: 700),
  });

  @override
  State<SpinningRefreshIcon> createState() => _SpinningRefreshIconState();
}

class _SpinningRefreshIconState extends State<SpinningRefreshIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: widget.duration,
    )..addStatusListener(_onStatus);

    if (widget.isSpinning) {
      _controller.repeat();
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      if (widget.isSpinning) {
        _controller.repeat();
      } else {
        _controller.reset();
      }
    }
  }

  @override
  void didUpdateWidget(covariant SpinningRefreshIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) {
      _controller.duration = widget.duration;
    }
    if (widget.isSpinning && !oldWidget.isSpinning) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (!widget.isSpinning && oldWidget.isSpinning) {
      if (_controller.isAnimating) {
        // Finish the current 360° turn cleanly so fast responses still show feedback.
        _controller.forward(from: _controller.value);
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_onStatus);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, child) => Transform.rotate(
        angle: _controller.value * 2 * math.pi,
        child: child,
      ),
      child: Icon(
        widget.icon,
        size: widget.size,
        color: widget.color,
      ),
    );
  }
}
