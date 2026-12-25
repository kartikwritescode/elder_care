/// Shared location freshness classification used across `LocationController`
/// and `CaregiverDashboardController` (single source of truth).
enum LocationFreshness {
  unknown,
  fresh,
  stale,
  outdated,
}

class LocationFreshnessHelper {
  LocationFreshnessHelper._();

  static const Duration warningThreshold = Duration(minutes: 15);
  static const Duration staleThreshold = Duration(minutes: 60);

  /// Classifies point age into fresh (<=15m), stale (15m..60m), or outdated (>=60m).
  static LocationFreshness computeFreshness(
    DateTime? updatedAt,
    DateTime now,
  ) {
    if (updatedAt == null) return LocationFreshness.unknown;
    final age = now.difference(updatedAt);
    if (age >= staleThreshold) return LocationFreshness.outdated;
    if (age > warningThreshold) return LocationFreshness.stale;
    return LocationFreshness.fresh;
  }

  /// Compact badge age (`Sync`, `Now`, `10m`, `1h`, `1d`).
  static String formatCompactAge(DateTime? last, DateTime now) {
    if (last == null) return 'Sync';
    final diff = now.difference(last);
    if (diff.inMinutes < 1) return 'Now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    return '${diff.inDays}d';
  }

  /// Verbose relative age (`just now`, `5 mins ago`, `2 hrs ago`, `3 days ago`).
  static String formatRelativeAge(DateTime updatedAt, DateTime now) {
    final diff = now.difference(updatedAt);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inMinutes < 60) {
      final mins = diff.inMinutes;
      return '$mins ${mins == 1 ? 'min' : 'mins'} ago';
    }
    if (diff.inHours < 24) {
      final hrs = diff.inHours;
      return '$hrs ${hrs == 1 ? 'hr' : 'hrs'} ago';
    }
    final days = diff.inDays;
    return '$days ${days == 1 ? 'day' : 'days'} ago';
  }

  /// Abbreviated dashboard relative age (`just now`, `5m ago`, `2h ago`, `3d ago`).
  static String formatShortAgo(DateTime local, DateTime now) {
    final diff = now.difference(local);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  /// Formats the location freshness subtitle shown on the caregiver dashboard.
  static String formatLocationStatus(
    DateTime? last,
    DateTime now, {
    bool isStale = false,
  }) {
    if (last == null) return 'Location unavailable';
    final freshness = computeFreshness(last, now);
    final ageStr = formatShortAgo(last, now);
    if (freshness == LocationFreshness.outdated) {
      return 'Location outdated • $ageStr';
    }
    if (isStale || freshness == LocationFreshness.stale) {
      return 'Location stale • $ageStr';
    }
    if (now.difference(last).inMinutes < 1) return 'Last updated just now';
    return 'Last updated $ageStr';
  }

  /// Formats `"Updated ..."` subtitle used on the dedicated Location screen.
  static String formatUpdatedLabel(DateTime? last, DateTime now) {
    if (last == null) return '';
    final diff = now.difference(last);
    if (diff.inMinutes < 1) return 'Updated just now';
    return 'Updated ${formatRelativeAge(last, now)}';
  }
}
