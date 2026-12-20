import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

/// Generates and caches crisp, high-DPI custom map markers styled for ElderCare.
class ElderCareMapMarkers {
  ElderCareMapMarkers._();

  static BitmapDescriptor? _receiverInside;
  static BitmapDescriptor? _receiverOutside;
  static BitmapDescriptor? _safeZoneCenter;
  static BitmapDescriptor? _pendingCenter;

  static Future<void>? _initFuture;

  /// Pre-renders all marker bitmaps once. Safe to call repeatedly.
  static Future<void> ensureInitialized() {
    return _initFuture ??= _buildAll();
  }

  static BitmapDescriptor get receiverInside =>
      _receiverInside ??
      BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueRose);

  static BitmapDescriptor get receiverOutside =>
      _receiverOutside ??
      BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueOrange);

  static BitmapDescriptor get safeZoneCenter =>
      _safeZoneCenter ??
      BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueAzure);

  static BitmapDescriptor get pendingCenter =>
      _pendingCenter ??
      BitmapDescriptor.defaultMarkerWithHue(BitmapDescriptor.hueCyan);

  static Future<void> _buildAll() async {
    try {
      final results = await Future.wait([
        _createPinMarker(
          primaryColor: const Color(0xFF1E2A78), // App nav navy for calm identity
          accentRingColor: const Color(0xFFE8EDFF),
          icon: Icons.person_rounded,
        ),
        _createPinMarker(
          primaryColor: const Color(0xFFD97706), // Warm warning amber when outside
          accentRingColor: const Color(0xFFFEF3C7),
          icon: Icons.person_rounded,
        ),
        _createBadgeMarker(
          fillColor: const Color(0xFF2B6F60), // Deep ElderCare teal
          haloColor: const Color(0xFF7AB7A7).withValues(alpha: 0.28),
          icon: Icons.shield_rounded,
          size: 96,
          iconSize: 40,
        ),
        _createBadgeMarker(
          fillColor: const Color(0xFF7AB7A7), // Lighter preview teal
          haloColor: const Color(0xFF2B6F60).withValues(alpha: 0.18),
          icon: Icons.add_location_alt_rounded,
          size: 96,
          iconSize: 40,
          dashedRing: true,
        ),
      ]);

      _receiverInside = results[0];
      _receiverOutside = results[1];
      _safeZoneCenter = results[2];
      _pendingCenter = results[3];
    } catch (e) {
      debugPrint('[ElderCareMapMarkers] Failed to generate custom markers: $e');
      _initFuture = null;
    }
  }

  /// Renders a modern teardrop pin anchored at its bottom tip (0.5, 0.94)
  /// so the receiver stands cleanly above a Safe Zone center if overlapped.
  static Future<BitmapDescriptor> _createPinMarker({
    required Color primaryColor,
    required Color accentRingColor,
    required IconData icon,
  }) async {
    const double width = 120;
    const double height = 144;
    const double cx = width / 2;
    const double headRadius = 38;
    const double headCy = 48;
    const double tipY = 132;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    // Subtle ground shadow ellipse
    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.20)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
    canvas.drawOval(
      Rect.fromCenter(center: const Offset(cx, tipY + 2), width: 32, height: 11),
      shadowPaint,
    );

    // Outer soft halo around the pin head
    final haloPaint = Paint()
      ..color = accentRingColor.withValues(alpha: 0.75)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(const Offset(cx, headCy), headRadius + 7, haloPaint);

    // Teardrop pin silhouette path
    final pinPath = Path()
      ..moveTo(cx, tipY)
      ..quadraticBezierTo(cx - 8, tipY - 26, cx - headRadius + 2, headCy + 14)
      ..arcToPoint(
        const Offset(cx + headRadius - 2, headCy + 14),
        radius: const Radius.circular(headRadius),
        largeArc: true,
      )
      ..quadraticBezierTo(cx + 8, tipY - 26, cx, tipY)
      ..close();

    // Soft drop shadow behind pin body
    final bodyShadow = Paint()
      ..color = Colors.black.withValues(alpha: 0.22)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
    canvas.save();
    canvas.translate(0, 3);
    canvas.drawPath(pinPath, bodyShadow);
    canvas.restore();

    // Crisp white border fill
    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    canvas.drawPath(pinPath, borderPaint);

    // Inner primary colored circle
    final fillPaint = Paint()
      ..color = primaryColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(const Offset(cx, headCy), headRadius - 5.5, fillPaint);

    // Small colored accent triangle filling the lower stem
    final innerTip = Path()
      ..moveTo(cx, tipY - 11)
      ..lineTo(cx - 12, headCy + 24)
      ..lineTo(cx + 12, headCy + 24)
      ..close();
    canvas.drawPath(innerTip, fillPaint);

    // Draw crisp white Material icon inside pin head
    _paintIcon(
      canvas: canvas,
      icon: icon,
      color: Colors.white,
      size: 40,
      center: const Offset(cx, headCy - 1),
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width.toInt(), height.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(
      byteData!.buffer.asUint8List(),
      width: 44,
      height: 52.8,
    );
  }

  /// Renders a calm circular badge anchored at (0.5, 0.5) for Safe Zone centers.
  static Future<BitmapDescriptor> _createBadgeMarker({
    required Color fillColor,
    required Color haloColor,
    required IconData icon,
    required double size,
    required double iconSize,
    bool dashedRing = false,
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final center = Offset(size / 2, size / 2);

    // Soft halo ring
    canvas.drawCircle(
      center,
      size * 0.46,
      Paint()
        ..color = haloColor
        ..style = PaintingStyle.fill,
    );

    if (dashedRing) {
      final ringPaint = Paint()
        ..color = fillColor.withValues(alpha: 0.75)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5;
      const int segments = 12;
      const double step = (2 * 3.141592653589793) / segments;
      final rect = Rect.fromCircle(center: center, radius: size * 0.44);
      for (int i = 0; i < segments; i++) {
        canvas.drawArc(rect, i * step, step * 0.55, false, ringPaint);
      }
    }

    // Subtle elevation shadow
    canvas.drawCircle(
      Offset(center.dx, center.dy + 2.5),
      size * 0.34,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.18)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );

    // Crisp white border circle
    canvas.drawCircle(
      center,
      size * 0.35,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill,
    );

    // Main badge circle
    canvas.drawCircle(
      center,
      size * 0.29,
      Paint()
        ..color = fillColor
        ..style = PaintingStyle.fill,
    );

    _paintIcon(
      canvas: canvas,
      icon: icon,
      color: Colors.white,
      size: iconSize * 0.85,
      center: center,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(size.toInt(), size.toInt());
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return BitmapDescriptor.bytes(
      byteData!.buffer.asUint8List(),
      width: 36,
      height: 36,
    );
  }

  static void _paintIcon({
    required Canvas canvas,
    required IconData icon,
    required Color color,
    required double size,
    required Offset center,
  }) {
    final textPainter = TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontSize: size,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          color: color,
        ),
      ),
    )..layout();

    textPainter.paint(
      canvas,
      Offset(
        center.dx - textPainter.width / 2,
        center.dy - textPainter.height / 2,
      ),
    );
  }
}
