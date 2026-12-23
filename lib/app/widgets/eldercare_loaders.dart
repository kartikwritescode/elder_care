import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Shared brand colors derived from `assets/images/eldercare_logo.png`
/// and ElderCare's soft sage / warm cream theme.
class ElderCareLoaderColors {
  ElderCareLoaderColors._();

  static const Color sage = Color(0xFF7AB7A7);
  static const Color sageLogo = Color(0xFF74A096);
  static const Color sageBright = Color(0xFF91D1BF);
  static const Color deepTeal = Color(0xFF2F5D58);
  static const Color mintLight = Color(0xFFEAF4F2);
  static const Color mintBorder = Color(0xFFC2DDD4);
  static const Color amber = Color(0xFFD9A44F);
  static const Color amberLight = Color(0xFFF3D79E);
  static const Color cream = Color(0xFFFDFAF6);
  static const Color nightTeal = Color(0xFF102422);
}

/// Shared geometry builder for the ElderCare heart + golden checkmark notch.
class _ShieldGeometry {
  _ShieldGeometry._();

  /// Builds the signature open heart contour (leaving the bottom checkmark notch)
  /// plus the checkmark path.
  static ({Path heart, Path check, Offset center, double scale}) openLogo(
    Size size, {
    double scaleFactor = 0.37,
  }) {
    final c = size.center(Offset(0, -size.shortestSide * 0.02));
    final s = size.shortestSide * scaleFactor;

    final heart = Path()
      ..moveTo(c.dx + s * 0.14, c.dy + s * 0.86)
      ..cubicTo(
        c.dx + s * 1.18,
        c.dy + s * 0.18,
        c.dx + s * 1.24,
        c.dy - s * 0.86,
        c.dx,
        c.dy - s * 0.34,
      )
      ..cubicTo(
        c.dx - s * 1.24,
        c.dy - s * 0.86,
        c.dx - s * 1.18,
        c.dy + s * 0.18,
        c.dx - s * 0.14,
        c.dy + s * 0.86,
      );

    final check = Path()
      ..moveTo(c.dx - s * 0.14, c.dy + s * 0.86)
      ..lineTo(c.dx, c.dy + s * 1.03)
      ..lineTo(c.dx + s * 0.28, c.dy + s * 0.72);

    return (heart: heart, check: check, center: c, scale: s);
  }

  /// Builds a single closed, seamless loop uniting the heart outline and the
  /// bottom checkmark notch so continuous streams flow without ever breaking.
  static ({Path loop, Offset center, double scale}) continuousLoop(
    Size size, {
    double scaleFactor = 0.37,
  }) {
    final c = size.center(Offset(0, -size.shortestSide * 0.02));
    final s = size.shortestSide * scaleFactor;

    final loop = Path()
      ..moveTo(c.dx + s * 0.12, c.dy + s * 0.85)
      ..cubicTo(
        c.dx + s * 1.18,
        c.dy + s * 0.18,
        c.dx + s * 1.24,
        c.dy - s * 0.86,
        c.dx,
        c.dy - s * 0.34,
      )
      ..cubicTo(
        c.dx - s * 1.24,
        c.dy - s * 0.86,
        c.dx - s * 1.18,
        c.dy + s * 0.18,
        c.dx - s * 0.14,
        c.dy + s * 0.84,
      )
      ..lineTo(c.dx, c.dy + s * 1.02)
      ..lineTo(c.dx + s * 0.12, c.dy + s * 0.85)
      ..close();

    return (loop: loop, center: c, scale: s);
  }

  /// Extracts a wrapped segment `[headFrac - tailFrac, headFrac)` on a closed
  /// contour and paints it as a silky tapered gradient ribbon.
  static void drawTaperedStream({
    required Canvas canvas,
    required Path path,
    required double headFrac,
    required double tailFrac,
    required double strokeWidth,
    required Color bodyColor,
    required Color headColor,
    int segments = 46,
  }) {
    final metrics = path.computeMetrics().toList();
    if (metrics.isEmpty) return;
    final m = metrics.first;
    final total = m.length;
    if (total <= 0) return;

    final segLen = (total * tailFrac) / segments;
    for (int i = 0; i < segments; i++) {
      // 0 = tail end, 1 = head end
      final t = i / (segments - 1);
      final rawEnd = (headFrac - (1.0 - t) * tailFrac) * total;
      double s = (rawEnd - segLen * 1.24) % total;
      if (s < 0) s += total;
      final e = s + segLen * 1.24;

      final color =
          Color.lerp(bodyColor, headColor, Curves.easeIn.transform(t))!
              .withValues(alpha: math.pow(t, 1.3).toDouble());
      final w = strokeWidth * (0.42 + 0.58 * t);

      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color;

      if (e <= total) {
        canvas.drawPath(m.extractPath(s, e), paint);
      } else {
        canvas.drawPath(m.extractPath(s, total), paint);
        canvas.drawPath(m.extractPath(0, e - total), paint);
      }
    }
  }
}

/// 1. PURE STREAM — Zero background splash, zero bloom, zero center dot.
///    A single silky continuous stream flowing endlessly around the ElderCare
///    shield heart & checkmark contour.
class ShieldStreamTraceLoader extends StatefulWidget {
  final double size;
  final bool darkSurface;

  const ShieldStreamTraceLoader({
    super.key,
    this.size = 112,
    this.darkSurface = false,
  });

  @override
  State<ShieldStreamTraceLoader> createState() =>
      _ShieldStreamTraceLoaderState();
}

class _ShieldStreamTraceLoaderState extends State<ShieldStreamTraceLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1900),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, __) => CustomPaint(
            painter: _ShieldStreamTracePainter(
              progress: _controller.value,
              darkSurface: widget.darkSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _ShieldStreamTracePainter extends CustomPainter {
  final double progress;
  final bool darkSurface;

  _ShieldStreamTracePainter({
    required this.progress,
    required this.darkSurface,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final geo = _ShieldGeometry.continuousLoop(size);
    final open = _ShieldGeometry.openLogo(size);
    final strokeW = (size.shortestSide * 0.068).clamp(3.6, 8.6);
    final sage = darkSurface
        ? ElderCareLoaderColors.sageBright
        : ElderCareLoaderColors.sageLogo;

    // Minimal anchor outline — no background circle, no splash, no dot
    canvas.drawPath(
      geo.loop,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * 0.86
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = sage.withValues(alpha: darkSurface ? 0.14 : 0.13),
    );

    // Subtle constant amber hint along the bottom notch
    canvas.drawPath(
      open.check,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * 0.78
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ElderCareLoaderColors.amber
            .withValues(alpha: darkSurface ? 0.24 : 0.22),
    );

    // Seamless flowing stream: sage ribbon melting into warm amber head
    _ShieldGeometry.drawTaperedStream(
      canvas: canvas,
      path: geo.loop,
      headFrac: progress,
      tailFrac: 0.48,
      strokeWidth: strokeW,
      bodyColor: sage,
      headColor: ElderCareLoaderColors.amber,
      segments: 48,
    );
  }

  @override
  bool shouldRepaint(covariant _ShieldStreamTracePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.darkSurface != darkSurface;
}

/// 2. DUAL CHASE — Minimal continuous stream with ZERO background splash.
///    Two opposite ribbons (sage & amber gold) chasing endlessly along the
///    shield contour with zero pause.
class ShieldDualChaseLoader extends StatefulWidget {
  final double size;
  final bool darkSurface;

  const ShieldDualChaseLoader({
    super.key,
    this.size = 112,
    this.darkSurface = false,
  });

  @override
  State<ShieldDualChaseLoader> createState() => _ShieldDualChaseLoaderState();
}

class _ShieldDualChaseLoaderState extends State<ShieldDualChaseLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, __) => CustomPaint(
            painter: _ShieldDualChasePainter(
              progress: _controller.value,
              darkSurface: widget.darkSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _ShieldDualChasePainter extends CustomPainter {
  final double progress;
  final bool darkSurface;

  _ShieldDualChasePainter({
    required this.progress,
    required this.darkSurface,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final geo = _ShieldGeometry.continuousLoop(size);
    final strokeW = (size.shortestSide * 0.064).clamp(3.4, 8.2);
    final sageHead = darkSurface
        ? ElderCareLoaderColors.sageBright
        : ElderCareLoaderColors.deepTeal;

    canvas.drawPath(
      geo.loop,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * 0.72
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ElderCareLoaderColors.sageLogo
            .withValues(alpha: darkSurface ? 0.14 : 0.12),
    );

    _ShieldGeometry.drawTaperedStream(
      canvas: canvas,
      path: geo.loop,
      headFrac: progress,
      tailFrac: 0.34,
      strokeWidth: strokeW,
      bodyColor: ElderCareLoaderColors.sageLogo,
      headColor: sageHead,
      segments: 38,
    );

    _ShieldGeometry.drawTaperedStream(
      canvas: canvas,
      path: geo.loop,
      headFrac: (progress + 0.5) % 1.0,
      tailFrac: 0.34,
      strokeWidth: strokeW,
      bodyColor: ElderCareLoaderColors.amber.withValues(alpha: 0.85),
      headColor: darkSurface
          ? ElderCareLoaderColors.amberLight
          : ElderCareLoaderColors.amber,
      segments: 38,
    );
  }

  @override
  bool shouldRepaint(covariant _ShieldDualChasePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.darkSurface != darkSurface;
}

/// 3. SILK INK — Ultra-minimal single stroke drawing on and sweeping cleanly
///    off the heart + golden checkmark. Zero background splash or dots.
class ShieldSilkDrawLoader extends StatefulWidget {
  final double size;
  final bool darkSurface;
  final Color? color;
  final Color? checkColor;

  const ShieldSilkDrawLoader({
    super.key,
    this.size = 72,
    this.darkSurface = false,
    this.color,
    this.checkColor,
  });

  @override
  State<ShieldSilkDrawLoader> createState() => _ShieldSilkDrawLoaderState();
}

class _ShieldSilkDrawLoaderState extends State<ShieldSilkDrawLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2100),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, __) => CustomPaint(
            painter: _ShieldSilkDrawPainter(
              progress: _controller.value,
              darkSurface: widget.darkSurface,
              heartColorOverride: widget.color,
              checkColorOverride: widget.checkColor,
            ),
          ),
        ),
      ),
    );
  }
}

class _ShieldSilkDrawPainter extends CustomPainter {
  final double progress;
  final bool darkSurface;
  final Color? heartColorOverride;
  final Color? checkColorOverride;

  _ShieldSilkDrawPainter({
    required this.progress,
    required this.darkSurface,
    this.heartColorOverride,
    this.checkColorOverride,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final geo = _ShieldGeometry.openLogo(size);
    final strokeW = (size.shortestSide * 0.068).clamp(1.75, 8.6);
    final sage = heartColorOverride ??
        (darkSurface
            ? ElderCareLoaderColors.sageBright
            : ElderCareLoaderColors.sageLogo);
    final checkColor = checkColorOverride ??
        (heartColorOverride != null
            ? heartColorOverride!.withValues(alpha: 0.92)
            : ElderCareLoaderColors.amber);

    canvas.drawPath(
      geo.heart,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * 0.72
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = sage.withValues(alpha: darkSurface ? 0.18 : 0.16),
    );
    canvas.drawPath(
      geo.check,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * 0.70
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = checkColor.withValues(alpha: darkSurface ? 0.22 : 0.18),
    );

    final heartMetrics = geo.heart.computeMetrics().toList();
    if (heartMetrics.isNotEmpty) {
      final hm = heartMetrics.first;
      final head = Curves.easeInOutCubic.transform(
        (progress / 0.52).clamp(0.0, 1.0),
      );
      final tail = Curves.easeInOutCubic.transform(
        ((progress - 0.36) / 0.56).clamp(0.0, 1.0),
      );
      if (head > tail + 0.005) {
        canvas.drawPath(
          hm.extractPath(hm.length * tail, hm.length * head),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeW
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = sage,
        );
      }
    }

    final checkMetrics = geo.check.computeMetrics().toList();
    if (checkMetrics.isNotEmpty) {
      final cm = checkMetrics.first;
      final head = Curves.easeOutCubic.transform(
        ((progress - 0.38) / 0.24).clamp(0.0, 1.0),
      );
      final tail = Curves.easeInCubic.transform(
        ((progress - 0.66) / 0.26).clamp(0.0, 1.0),
      );
      if (head > tail + 0.005) {
        canvas.drawPath(
          cm.extractPath(cm.length * tail, cm.length * head),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeW * 0.96
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = checkColor,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ShieldSilkDrawPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.darkSurface != darkSurface ||
      oldDelegate.heartColorOverride != heartColorOverride ||
      oldDelegate.checkColorOverride != checkColorOverride;
}

/// 4. CLASSIC GLOW — The original Shield of Care with golden drawing tip,
///    checkmark notch pop, soft breathing center dot, and radiant bloom.
class HeartCheckTraceLoader extends StatefulWidget {
  final double size;
  final bool darkSurface;

  const HeartCheckTraceLoader({
    super.key,
    this.size = 112,
    this.darkSurface = false,
  });

  @override
  State<HeartCheckTraceLoader> createState() => _HeartCheckTraceLoaderState();
}

class _HeartCheckTraceLoaderState extends State<HeartCheckTraceLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Verifying safety',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, __) {
            return CustomPaint(
              painter: _HeartCheckTracePainter(
                progress: _controller.value,
                darkSurface: widget.darkSurface,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _HeartCheckTracePainter extends CustomPainter {
  final double progress;
  final bool darkSurface;

  _HeartCheckTracePainter({required this.progress, required this.darkSurface});

  @override
  void paint(Canvas canvas, Size size) {
    final geo = _ShieldGeometry.openLogo(size, scaleFactor: 0.36);
    final c = geo.center;
    final s = geo.scale;
    final strokeW = (size.shortestSide * 0.072).clamp(4.0, 9.0);

    final ghostColor = ElderCareLoaderColors.sageLogo
        .withValues(alpha: darkSurface ? 0.20 : 0.18);
    canvas.drawPath(
      geo.heart,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ghostColor,
    );
    canvas.drawPath(
      geo.check,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * 0.88
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ElderCareLoaderColors.amber
            .withValues(alpha: darkSurface ? 0.22 : 0.18),
    );

    final fadeOut = progress > 0.86
        ? (1.0 - (progress - 0.86) / 0.14).clamp(0.0, 1.0)
        : 1.0;

    final heartT = Curves.easeInOutCubic
        .transform((progress / 0.56).clamp(0.0, 1.0));
    final checkT = Curves.easeOutBack
        .transform(((progress - 0.48) / 0.24).clamp(0.0, 1.0))
        .clamp(0.0, 1.0);

    if (progress > 0.64 && progress < 0.94) {
      final bloomT = ((progress - 0.64) / 0.30).clamp(0.0, 1.0);
      final bloomAlpha = math.sin(bloomT * math.pi) * 0.22;
      canvas.drawCircle(
        c,
        s * (0.75 + 0.55 * bloomT),
        Paint()..color = ElderCareLoaderColors.amber.withValues(alpha: bloomAlpha),
      );
    }

    final heartColor = (darkSurface
            ? ElderCareLoaderColors.sageBright
            : ElderCareLoaderColors.sageLogo)
        .withValues(alpha: fadeOut);

    final heartMetrics = geo.heart.computeMetrics().toList();
    if (heartMetrics.isNotEmpty && heartT > 0) {
      final m = heartMetrics.first;
      canvas.drawPath(
        m.extractPath(0, m.length * heartT),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeW
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = heartColor,
      );

      if (heartT < 0.99) {
        final tang = m.getTangentForOffset(m.length * heartT);
        if (tang != null) {
          canvas.drawCircle(
            tang.position,
            strokeW * 0.95,
            Paint()
              ..color = ElderCareLoaderColors.amber.withValues(alpha: 0.35),
          );
          canvas.drawCircle(
            tang.position,
            strokeW * 0.48,
            Paint()..color = ElderCareLoaderColors.amber,
          );
        }
      }
    }

    final checkMetrics = geo.check.computeMetrics().toList();
    if (checkMetrics.isNotEmpty && checkT > 0) {
      final cm = checkMetrics.first;
      canvas.drawPath(
        cm.extractPath(0, cm.length * checkT),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeW * 0.92
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = ElderCareLoaderColors.amber.withValues(alpha: fadeOut),
      );
    }

    final breathe = 0.5 + 0.5 * math.sin(progress * 2 * math.pi * 2);
    canvas.drawCircle(
      c.translate(0, s * 0.10),
      s * (0.14 + 0.03 * breathe),
      Paint()
        ..color = ElderCareLoaderColors.amber
            .withValues(alpha: (darkSurface ? 0.24 : 0.18) * fadeOut),
    );
    canvas.drawCircle(
      c.translate(0, s * 0.10),
      s * 0.075,
      Paint()
        ..color = ElderCareLoaderColors.amber
            .withValues(alpha: (0.75 + 0.25 * breathe) * fadeOut),
    );
  }

  @override
  bool shouldRepaint(covariant _HeartCheckTracePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.darkSurface != darkSurface;
}

/// 5. ECHO RIBBON — Minimal concentric double heart contour tracing in
///    opposite phases. Zero background splash.
class ShieldEchoRibbonLoader extends StatefulWidget {
  final double size;
  final bool darkSurface;

  const ShieldEchoRibbonLoader({
    super.key,
    this.size = 112,
    this.darkSurface = false,
  });

  @override
  State<ShieldEchoRibbonLoader> createState() => _ShieldEchoRibbonLoaderState();
}

class _ShieldEchoRibbonLoaderState extends State<ShieldEchoRibbonLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, __) => CustomPaint(
            painter: _ShieldEchoRibbonPainter(
              progress: _controller.value,
              darkSurface: widget.darkSurface,
            ),
          ),
        ),
      ),
    );
  }
}

class _ShieldEchoRibbonPainter extends CustomPainter {
  final double progress;
  final bool darkSurface;

  _ShieldEchoRibbonPainter({
    required this.progress,
    required this.darkSurface,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final outer = _ShieldGeometry.continuousLoop(size, scaleFactor: 0.39);
    final inner = _ShieldGeometry.continuousLoop(size, scaleFactor: 0.265);
    final outerW = (size.shortestSide * 0.056).clamp(3.0, 7.2);
    final innerW = (size.shortestSide * 0.032).clamp(2.0, 4.4);

    final sage = darkSurface
        ? ElderCareLoaderColors.sageBright
        : ElderCareLoaderColors.sageLogo;

    canvas.drawPath(
      outer.loop,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = outerW * 0.55
        ..color = sage.withValues(alpha: darkSurface ? 0.14 : 0.12),
    );
    canvas.drawPath(
      inner.loop,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = innerW * 0.7
        ..color = ElderCareLoaderColors.amber
            .withValues(alpha: darkSurface ? 0.16 : 0.14),
    );

    _ShieldGeometry.drawTaperedStream(
      canvas: canvas,
      path: outer.loop,
      headFrac: progress,
      tailFrac: 0.42,
      strokeWidth: outerW,
      bodyColor: sage,
      headColor: darkSurface
          ? const Color(0xFFBDF0E1)
          : ElderCareLoaderColors.deepTeal,
      segments: 44,
    );

    _ShieldGeometry.drawTaperedStream(
      canvas: canvas,
      path: inner.loop,
      headFrac: (1.0 - progress) % 1.0,
      tailFrac: 0.40,
      strokeWidth: innerW,
      bodyColor: ElderCareLoaderColors.amber.withValues(alpha: 0.75),
      headColor: darkSurface
          ? ElderCareLoaderColors.amberLight
          : ElderCareLoaderColors.amber,
      segments: 34,
    );
  }

  @override
  bool shouldRepaint(covariant _ShieldEchoRibbonPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.darkSurface != darkSurface;
}

/// 6. PULSE CHECK — Minimal continuous shield line where a warm golden pulse
///    sweeps across the checkmark notch once per beat. No background splash.
class ShieldPulseLineLoader extends StatefulWidget {
  final double size;
  final bool darkSurface;

  const ShieldPulseLineLoader({
    super.key,
    this.size = 112,
    this.darkSurface = false,
  });

  @override
  State<ShieldPulseLineLoader> createState() => _ShieldPulseLineLoaderState();
}

class _ShieldPulseLineLoaderState extends State<ShieldPulseLineLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading',
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (_, __) {
            final bump = math.exp(
              -math.pow(((_controller.value - 0.86) * 14), 2),
            );
            final scale = 1.0 + 0.055 * bump;
            return Transform.scale(
              scale: scale,
              child: CustomPaint(
                painter: _ShieldPulseLinePainter(
                  progress: _controller.value,
                  darkSurface: widget.darkSurface,
                  checkGlow: bump.toDouble(),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ShieldPulseLinePainter extends CustomPainter {
  final double progress;
  final bool darkSurface;
  final double checkGlow;

  _ShieldPulseLinePainter({
    required this.progress,
    required this.darkSurface,
    required this.checkGlow,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final geo = _ShieldGeometry.continuousLoop(size);
    final open = _ShieldGeometry.openLogo(size);
    final strokeW = (size.shortestSide * 0.068).clamp(3.6, 8.6);
    final sage = darkSurface
        ? ElderCareLoaderColors.sageBright
        : ElderCareLoaderColors.sageLogo;

    canvas.drawPath(
      open.heart,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * 0.88
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = sage.withValues(alpha: darkSurface ? 0.34 : 0.32),
    );

    canvas.drawPath(
      open.check,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeW * (0.90 + 0.14 * checkGlow)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = ElderCareLoaderColors.amber.withValues(
          alpha: (0.48 + 0.52 * checkGlow).clamp(0.0, 1.0),
        ),
    );

    _ShieldGeometry.drawTaperedStream(
      canvas: canvas,
      path: geo.loop,
      headFrac: progress,
      tailFrac: 0.24,
      strokeWidth: strokeW * 1.05,
      bodyColor: sage.withValues(alpha: 0.45),
      headColor: darkSurface
          ? const Color(0xFFFFFFFF)
          : ElderCareLoaderColors.deepTeal,
      segments: 30,
    );
  }

  @override
  bool shouldRepaint(covariant _ShieldPulseLinePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.darkSurface != darkSurface ||
      oldDelegate.checkGlow != checkGlow;
}
