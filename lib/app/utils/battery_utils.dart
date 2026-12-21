import 'package:flutter/material.dart';

/// Unified battery threshold constants and color helper used across
/// caregiver and receiver status widgets.
class BatteryStyle {
  static const int lowThreshold = 20;
  static const int warningThreshold = 40;

  static Color colorForLevel(int percent) {
    if (percent <= lowThreshold) return Colors.red;
    if (percent <= warningThreshold) return Colors.orange;
    return Colors.green;
  }

  static IconData iconForState(int percent, {required bool isCharging}) {
    if (isCharging) return Icons.battery_charging_full;
    if (percent <= lowThreshold) return Icons.battery_alert;
    return Icons.battery_full;
  }
}
