import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'adaptive_location_policy.dart';

class ReceiverLocationUpdate {
  final String receiverId;
  final double latitude;
  final double longitude;
  final DateTime updatedAt;
  final String rawUpdatedAt;

  const ReceiverLocationUpdate({
    required this.receiverId,
    required this.latitude,
    required this.longitude,
    required this.updatedAt,
    required this.rawUpdatedAt,
  });
}

typedef ReceiverLocationListener = void Function(ReceiverLocationUpdate update);

class _TopicEntry {
  final String receiverId;
  final Set<ReceiverLocationListener> listeners = {};
  RealtimeChannel? channel;
  bool isSubscribing = false;

  _TopicEntry(this.receiverId);
}

/// Shared, reference-counted manager for Supabase Realtime `tracking:<receiverId>`
/// broadcast subscriptions. Ensures at most ONE active channel per receiver topic
/// across CaregiverDashboardController, LocationController, and future listeners.
class LocationRealtimeManager {
  LocationRealtimeManager._();

  static final LocationRealtimeManager instance = LocationRealtimeManager._();

  final Map<String, _TopicEntry> _topics = {};

  SupabaseClient? _overrideClient;
  SupabaseClient get _client => _overrideClient ?? Supabase.instance.client;

  @visibleForTesting
  void setTestClient(SupabaseClient? client) {
    _overrideClient = client;
  }

  /// Active topic count (useful for diagnostics & testing).
  int get activeTopicCount => _topics.length;

  /// Registered listener count for [receiverId].
  int listenerCountFor(String receiverId) =>
      _topics[receiverId]?.listeners.length ?? 0;

  /// Subscribes [listener] to `tracking:<receiverId>`.
  /// Returns an idempotent unsubscribe callback.
  VoidCallback subscribe(
    String receiverId,
    ReceiverLocationListener listener, {
    bool connectRealtime = true,
  }) {
    if (receiverId.isEmpty) {
      return () {};
    }

    final entry = _topics.putIfAbsent(receiverId, () => _TopicEntry(receiverId));
    entry.listeners.add(listener);

    if (connectRealtime && entry.channel == null && !entry.isSubscribing) {
      _attachChannel(entry);
    }

    return () => unsubscribe(receiverId, listener);
  }

  /// Removes [listener] from `tracking:<receiverId>` and closes the channel
  /// once the last listener unregisters.
  void unsubscribe(String receiverId, ReceiverLocationListener listener) {
    final entry = _topics[receiverId];
    if (entry == null) return;

    entry.listeners.remove(listener);
    if (entry.listeners.isEmpty) {
      _detachChannel(entry);
      _topics.remove(receiverId);
      debugPrint('📡 [LocationRealtimeManager] Closed tracking:$receiverId (no listeners)');
    }
  }

  /// Re-attaches any active topic channels (e.g., on app resume after network drop).
  void ensureConnected() {
    for (final entry in _topics.values) {
      if (entry.listeners.isNotEmpty && entry.channel == null && !entry.isSubscribing) {
        _attachChannel(entry);
      }
    }
  }

  /// Forcefully re-subscribes all active channels (used after reconnect/resume).
  void reconnectAll() {
    for (final entry in _topics.values) {
      if (entry.listeners.isEmpty) continue;
      _detachChannel(entry);
      _attachChannel(entry);
    }
  }

  /// Closes and removes subscriptions for a single [receiverId] without
  /// affecting other linked receivers' realtime tracking streams.
  void clearReceiver(String receiverId) {
    final entry = _topics.remove(receiverId);
    if (entry == null) return;
    _detachChannel(entry);
    entry.listeners.clear();
    debugPrint('🧹 [LocationRealtimeManager] Cleared tracking:$receiverId');
  }

  /// Removes all listeners and channels immediately (called on logout).
  void clearAll() {
    for (final entry in _topics.values) {
      _detachChannel(entry);
      entry.listeners.clear();
    }
    _topics.clear();
    debugPrint('🧹 [LocationRealtimeManager] Cleared all tracking subscriptions');
  }

  /// Parses and validates a raw `location_update` broadcast payload.
  static ReceiverLocationUpdate? parsePayload(
    String receiverId,
    Map<String, dynamic> payload,
  ) {
    final latNum = (payload['latitude'] as num?) ?? (payload['lat'] as num?);
    final lngNum = (payload['longitude'] as num?) ?? (payload['lng'] as num?);
    if (latNum == null || lngNum == null) return null;

    final lat = latNum.toDouble();
    final lng = lngNum.toDouble();
    if (!AdaptiveLocationPolicy.isValidLatLng(lat, lng)) return null;

    final rawUpdated =
        payload['updated_at']?.toString() ?? DateTime.now().toUtc().toIso8601String();
    final parsedLocal = DateTime.tryParse(rawUpdated)?.toLocal() ?? DateTime.now();

    return ReceiverLocationUpdate(
      receiverId: receiverId,
      latitude: lat,
      longitude: lng,
      updatedAt: parsedLocal,
      rawUpdatedAt: rawUpdated,
    );
  }

  @visibleForTesting
  void dispatchForTest(String receiverId, Map<String, dynamic> payload) {
    _dispatch(receiverId, payload);
  }

  void _attachChannel(_TopicEntry entry) {
    entry.isSubscribing = true;
    final channelName = 'tracking:${entry.receiverId}';
    try {
      final channel = _client.channel(
        channelName,
        opts: const RealtimeChannelConfig(private: true),
      );
      entry.channel = channel;

      channel
          .onBroadcast(
            event: 'location_update',
            callback: (payload) => _dispatch(entry.receiverId, payload),
          )
          .subscribe((status, [error]) {
        if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut) {
          debugPrint('⚠️ [LocationRealtimeManager] $channelName status=$status err=$error');
        } else if (status == RealtimeSubscribeStatus.subscribed) {
          debugPrint('✅ [LocationRealtimeManager] Subscribed to $channelName');
        }
      });
    } catch (e) {
      debugPrint('⚠️ [LocationRealtimeManager] Failed subscribing $channelName: $e');
      entry.channel = null;
    } finally {
      entry.isSubscribing = false;
    }
  }

  void _detachChannel(_TopicEntry entry) {
    final channel = entry.channel;
    entry.channel = null;
    if (channel != null) {
      try {
        channel.unsubscribe();
        _client.removeChannel(channel);
      } catch (_) {}
    }
  }

  void _dispatch(String receiverId, Map<String, dynamic> payload) {
    final entry = _topics[receiverId];
    if (entry == null || entry.listeners.isEmpty) return;

    final update = parsePayload(receiverId, payload);
    if (update == null) return;

    // Copy snapshot so listeners can safely unsubscribe during dispatch.
    final snapshot = List<ReceiverLocationListener>.from(entry.listeners);
    for (final listener in snapshot) {
      try {
        listener(update);
      } catch (e) {
        debugPrint('⚠️ [LocationRealtimeManager] Listener error on $receiverId: $e');
      }
    }
  }
}
