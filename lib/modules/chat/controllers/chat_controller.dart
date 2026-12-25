import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../app/utils/app_snackbar.dart';
import '../../../core/models/message_model.dart';
import '../../../core/services/app_logger.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/fcm_service.dart';
import '../../auth/controllers/auth_controller.dart';
import '../../dashboard/controllers/nav_controller.dart';

class ChatController extends GetxController {
  /// Tracks active tagged ChatController IDs so logout cleanup can close all of them.
  static final Set<String> activeChatIds = <String>{};
  static final Map<String, ChatController> _activeInstances = {};

  /// Tracks the currently visible chat ID inside MainScaffold tab 1 for banner suppression.
  static String? currentlyVisibleChatId;
  static String? _pausedVisibleChatId;
  static bool isAppPaused = false;

  static const int pageSize = 50;
  static const int maxMessageLength = 4000;
  static const Duration _timeout = Duration(seconds: 15);
  static const int _maxReconnectAttempts = 6;
  static final math.Random _jitterRng = math.Random();

  /// Atomically returns true if foreground push banners for [chatId] should be
  /// suppressed (either marked visible, or active on tab 1 during a tab-switch
  /// frame before the Realtime resubscribe finishes).
  static bool shouldSuppressNotification(String? chatId) {
    final trimmed = chatId?.trim();
    if (trimmed == null || trimmed.isEmpty) return false;
    if (currentlyVisibleChatId == trimmed) return true;
    if (!isAppPaused &&
        activeChatIds.contains(trimmed) &&
        Get.isRegistered<NavController>() &&
        Get.find<NavController>().selectedIndex.value == 1) {
      currentlyVisibleChatId = trimmed;
      return true;
    }
    return false;
  }

  /// Called when the app moves to background so incoming messages are not marked seen.
  static void handleAppPaused() {
    isAppPaused = true;
    _pausedVisibleChatId = currentlyVisibleChatId;
    currentlyVisibleChatId = null;
  }

  /// Called when the app returns to foreground to restore active chat visibility,
  /// re-subscribe disconnected channels, and catch up on missed messages.
  static void handleAppResumed() {
    isAppPaused = false;
    final prev = _pausedVisibleChatId;
    _pausedVisibleChatId = null;
    if (prev != null && activeChatIds.contains(prev)) {
      final isTabVisible = !Get.isRegistered<NavController>() ||
          Get.find<NavController>().selectedIndex.value == 1;
      if (isTabVisible) {
        currentlyVisibleChatId = prev;
      }
      final ctrl = _activeInstances[prev];
      if (ctrl != null && !ctrl.isClosed && isTabVisible) {
        ctrl._onAppResumed();
      }
    }
  }

  final SupabaseClient? _supabase;
  SupabaseClient get supabase => _supabase ?? Supabase.instance.client;

  ChatController({SupabaseClient? supabase}) : _supabase = supabase;

  final messages = <MessageModel>[].obs;
  final failedMessages = <MessageModel>[].obs;
  final loading = true.obs;
  final isLoadingMore = false.obs;
  final hasMoreMessages = true.obs;
  final isSending = false.obs;

  final partnerName = "Care Partner".obs;
  final partnerImage = RxnString();

  String? _chatId;
  String? _partnerId;
  int _tempIdCounter = -1;
  final Map<int, String> _clientMessageIds = {};
  final Set<int> _retryingFailedIds = {};

  /// Builds a privacy-safe push notification preview (never leaks plaintext
  /// chat content into FCM payloads or OS lockscreens).
  @visibleForTesting
  static String buildPrivacySafePushBody(String senderName) {
    final clean = senderName.trim();
    if (clean.isEmpty || clean == 'Someone') {
      return 'New message in ElderCare';
    }
    return 'New message from $clean';
  }

  /// Generates a UUIDv4-formatted idempotency key for chat send/retry deduplication.
  @visibleForTesting
  static String generateClientMessageId([math.Random? rng]) {
    final r = rng ?? math.Random.secure();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20, 32)}';
  }

  String? get activeChatId => _chatId;
  String? get partnerId => _partnerId;

  RealtimeChannel? _channel;
  bool _channelSubscribed = false;
  int _channelGeneration = 0;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  DateTime? lastMessageTimestamp;
  Worker? _navWorker;

  void initChat({
    required String chatId,
    required String partnerId,
    required String partnerName,
    String? partnerImage,
  }) {
    final switchingChat = _chatId != null && _chatId != chatId;
    if (switchingChat) {
      unsubscribeRealtime();
      activeChatIds.remove(_chatId);
      _activeInstances.remove(_chatId);
      if (currentlyVisibleChatId == _chatId) {
        currentlyVisibleChatId = null;
      }
      messages.clear();
      failedMessages.clear();
      hasMoreMessages.value = true;
      lastMessageTimestamp = null;
    }

    _chatId = chatId;
    _partnerId = partnerId;
    this.partnerName.value = partnerName;
    this.partnerImage.value = partnerImage;
    activeChatIds.add(chatId);
    _activeInstances[chatId] = this;

    final isTabVisible = !Get.isRegistered<NavController>() ||
        Get.find<NavController>().selectedIndex.value == 1;
    if (isTabVisible) {
      currentlyVisibleChatId = chatId;
    }

    _restoreFailedMessages(chatId);
    _loadMessages();
    _subscribe();
    _markMessagesAsSeen();
    _setupNavListener();
  }

  String _failedCacheKey(String chatId) {
    String? uid;
    try {
      uid = supabase.auth.currentUser?.id;
    } catch (_) {}
    if (uid != null && uid.isNotEmpty) {
      return CacheService.userKey(uid, 'failed_messages_$chatId');
    }
    return CacheService.userKey(chatId, 'failed_messages');
  }

  Future<void> clearFailedMessagesCache() async {
    final chatId = _chatId;
    if (chatId == null) return;
    String? uid;
    try {
      uid = supabase.auth.currentUser?.id;
    } catch (_) {}
    if (uid != null && uid.isNotEmpty) {
      await CacheService.instance.remove(
        CacheService.userKey(uid, 'failed_messages_$chatId'),
      );
      await CacheService.instance.remove(
        CacheService.userKey(uid, 'failed_messages:$chatId'),
      );
    }
    await CacheService.instance.remove(
      CacheService.userKey(chatId, 'failed_messages'),
    );
  }

  void _restoreFailedMessages(String chatId) {
    try {
      final cached = CacheService.instance.get<List<MessageModel>>(
        _failedCacheKey(chatId),
        fromJson: (raw) {
          if (raw is! List) return <MessageModel>[];
          return raw
              .whereType<Map>()
              .map((e) => MessageModel.fromJson(Map<String, dynamic>.from(e)))
              .toList();
        },
      );
      if (cached != null && cached.data.isNotEmpty) {
        failedMessages.value = cached.data;
        final minId = cached.data
            .map((m) => m.id)
            .reduce((a, b) => a < b ? a : b);
        if (minId <= _tempIdCounter) {
          _tempIdCounter = minId - 1;
        }
      }
    } catch (_) {
      // Best-effort cache restore (CacheService may be uninitialized in tests).
    }
  }

  void _persistFailedMessages(String chatId) {
    try {
      if (failedMessages.isEmpty) {
        unawaited(CacheService.instance.remove(_failedCacheKey(chatId)));
      } else {
        unawaited(CacheService.instance.set(
          _failedCacheKey(chatId),
          failedMessages.map((m) => m.toJson()).toList(),
        ));
      }
    } catch (_) {
      // Best-effort cache persistence.
    }
  }

  /// Inserts a message in descending `(createdAt, id)` order only if its
  /// [MessageModel.id] is not already present, preventing duplicates and
  /// keeping out-of-order replays correctly positioned.
  @visibleForTesting
  bool mergeIncomingMessage(MessageModel msg, {bool prepend = true}) {
    if (msg.id > 0 &&
        (lastMessageTimestamp == null ||
            msg.createdAt.isAfter(lastMessageTimestamp!))) {
      lastMessageTimestamp = msg.createdAt;
    }
    if (messages.any((m) => m.id == msg.id)) return false;
    final idx = messages.indexWhere((cur) {
      final cmp = msg.createdAt.compareTo(cur.createdAt);
      if (cmp != 0) return cmp > 0;
      if (msg.id >= 0 && cur.id >= 0) return msg.id > cur.id;
      return msg.id < 0 && cur.id >= 0;
    });
    if (idx == -1) {
      messages.add(msg);
    } else {
      messages.insert(idx, msg);
    }
    return true;
  }

  void _setupNavListener() {
    _navWorker?.dispose();
    if (Get.isRegistered<NavController>()) {
      final nav = Get.find<NavController>();
      _navWorker = ever<int>(nav.selectedIndex, (index) {
        if (index == 1) {
          if (!isAppPaused) {
            currentlyVisibleChatId = _chatId;
          }
          resumeRealtime();
        } else {
          if (currentlyVisibleChatId == _chatId) {
            currentlyVisibleChatId = null;
          }
          unsubscribeRealtime();
        }
      });
    }
  }

  void unsubscribeRealtime() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _channelGeneration++;
    _channelSubscribed = false;
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      debugPrint(
          "🔌 [ChatController] Unsubscribing from Realtime channel: chat:$_chatId");
      try {
        ch.unsubscribe();
        supabase.removeChannel(ch);
      } catch (e) {
        debugPrint("Error removing chat channel: $e");
      }
    }
  }

  void _onAppResumed() {
    if (_chatId == null || isClosed) return;
    if (_channel == null || !_channelSubscribed) {
      _subscribe();
    }
    unawaited(fetchMissedMessages());
    unawaited(_markMessagesAsSeen());
  }

  void resumeRealtime() {
    if (_chatId == null) return;
    if (_channel != null && _channelSubscribed) return;
    debugPrint(
        "🔌 [ChatController] Re-subscribing to Realtime channel: chat:$_chatId");
    if (lastMessageTimestamp != null) {
      unawaited(fetchMissedMessages());
    } else {
      unawaited(_loadMessages());
    }
    _subscribe();
    unawaited(_markMessagesAsSeen());
  }

  @override
  void onClose() {
    _navWorker?.dispose();
    unsubscribeRealtime();
    if (_chatId != null) {
      activeChatIds.remove(_chatId);
      _activeInstances.remove(_chatId);
      if (currentlyVisibleChatId == _chatId) {
        currentlyVisibleChatId = null;
      }
    }
    _chatId = null;
    _partnerId = null;
    super.onClose();
  }

  /// LOAD MESSAGES (Descending for reverse ListView)
  Future<void> _loadMessages() async {
    final chatId = _chatId;
    if (chatId == null) return;

    try {
      loading.value = true;

      final response = await supabase
          .from('messages')
          .select()
          .eq('chat_id', chatId)
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .limit(pageSize)
          .timeout(_timeout);

      if (isClosed || _chatId != chatId) return;

      final loaded = (response as List)
          .map((e) => MessageModel.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();

      messages.value = loaded;
      if (loaded.isNotEmpty) {
        lastMessageTimestamp = loaded.first.createdAt;
      }
      hasMoreMessages.value = loaded.length >= pageSize;
    } catch (e) {
      debugPrint("Load messages error: $e");
    } finally {
      if (!isClosed) {
        loading.value = false;
      }
    }
  }

  /// Fetches any messages newer than [lastMessageTimestamp] after reconnect/resume.
  Future<void> fetchMissedMessages() async {
    final chatId = _chatId;
    if (chatId == null || isClosed) return;
    final since = lastMessageTimestamp;
    if (since == null) {
      await _loadMessages();
      return;
    }

    try {
      final response = await supabase
          .from('messages')
          .select()
          .eq('chat_id', chatId)
          .gt('created_at', since.toUtc().toIso8601String())
          .order('created_at', ascending: true)
          .limit(pageSize)
          .timeout(_timeout);

      if (isClosed || _chatId != chatId) return;
      for (final raw in (response as List)) {
        final msg = MessageModel.fromJson(Map<String, dynamic>.from(raw as Map));
        mergeIncomingMessage(msg, prepend: true);
      }
    } catch (e) {
      AppLogger.warn('ChatController', 'fetchMissedMessages failed: $e');
    }
  }

  /// Cursor-based pagination loading older messages beyond the initial 50.
  Future<void> loadMoreMessages() async {
    final chatId = _chatId;
    if (chatId == null ||
        isClosed ||
        isLoadingMore.value ||
        !hasMoreMessages.value ||
        messages.isEmpty) {
      return;
    }

    final persistedMessages = messages.where((m) => m.id > 0);
    if (persistedMessages.isEmpty) return;
    final oldest = persistedMessages.last;
    final oldestCursor = oldest.createdAt.toUtc().toIso8601String();
    final oldestId = oldest.id;
    isLoadingMore.value = true;

    try {
      final response = await supabase
          .from('messages')
          .select()
          .eq('chat_id', chatId)
          .or('created_at.lt.$oldestCursor,and(created_at.eq.$oldestCursor,id.lt.$oldestId)')
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .limit(pageSize)
          .timeout(_timeout);

      if (isClosed || _chatId != chatId) return;

      final older = (response as List)
          .map((e) => MessageModel.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();

      for (final msg in older) {
        mergeIncomingMessage(msg, prepend: false);
      }
      hasMoreMessages.value = older.length >= pageSize;
    } catch (e) {
      debugPrint("Load more messages error: $e");
    } finally {
      if (!isClosed) {
        isLoadingMore.value = false;
      }
    }
  }

  /// SEEN STATUS
  Future<void> _markMessagesAsSeen() async {
    final chatId = _chatId;
    final partnerId = _partnerId;
    if (chatId == null || partnerId == null || isClosed) return;

    try {
      final updated = await supabase
          .from('messages')
          .update({'is_seen': true})
          .eq('chat_id', chatId)
          .eq('sender_id', partnerId)
          .eq('is_seen', false)
          .select('id')
          .timeout(_timeout);
      if ((updated as List).isEmpty) {
        AppLogger.debug('ChatController', 'markMessagesAsSeen updated 0 rows for chat=$chatId');
      }
    } catch (e) {
      AppLogger.warn('ChatController', 'Mark messages seen error: $e');
    }
  }

  void _scheduleReconnect(int generation) {
    if (isClosed || generation != _channelGeneration || isAppPaused) return;
    if (_reconnectAttempt >= _maxReconnectAttempts) {
      AppLogger.warn('ChatController', 'Max reconnect attempts reached for chat:$_chatId');
      return;
    }
    final baseSec = math.min(60, 2 * math.pow(2, _reconnectAttempt).toInt());
    final jitterMs = (_jitterRng.nextDouble() * 1000).round();
    _reconnectAttempt++;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: baseSec, milliseconds: jitterMs), () {
      if (isClosed || generation != _channelGeneration || isAppPaused || _chatId == null) {
        return;
      }
      _subscribe();
    });
  }

  void _subscribe() {
    final chatId = _chatId;
    if (chatId == null) return;
    unsubscribeRealtime();
    final gen = ++_channelGeneration;

    _channel = supabase.channel('chat:$chatId')
      ..onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'chat_id',
          value: chatId,
        ),
        callback: (payload) async {
          if (isClosed || gen != _channelGeneration || _chatId != chatId) return;
          try {
            final msg = MessageModel.fromJson(
              Map<String, dynamic>.from(payload.newRecord),
            );
            mergeIncomingMessage(msg, prepend: true);

            if (msg.senderId == _partnerId && currentlyVisibleChatId == chatId) {
              await _markMessagesAsSeen();
            }
          } catch (e) {
            debugPrint("Chat insert payload error: $e");
          }
        },
      )
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'chat_id',
          value: chatId,
        ),
        callback: (payload) {
          if (isClosed || gen != _channelGeneration || _chatId != chatId) return;
          try {
            final updated = MessageModel.fromJson(
              Map<String, dynamic>.from(payload.newRecord),
            );
            final index = messages.indexWhere((m) => m.id == updated.id);
            if (index != -1) {
              messages[index] = updated;
              messages.refresh();
            }
          } catch (e) {
            debugPrint("Chat update payload error: $e");
          }
        },
      )
      ..subscribe((status, [error]) {
        if (isClosed || gen != _channelGeneration || _chatId != chatId) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _channelSubscribed = true;
          _reconnectAttempt = 0;
          debugPrint("✅ Subscribed to chat:$chatId");
        } else if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.closed) {
          _channelSubscribed = false;
          AppLogger.warn('ChatController', 'chat:$chatId status=$status err=$error');
          _scheduleReconnect(gen);
        }
      });
  }

  /// Sends a message and returns `true` only if the DB insert succeeded.
  /// Inserts an optimistic local bubble, reconciles it with the server row on
  /// success, and moves it to [failedMessages] on failure.
  Future<bool> sendMessage(String text, {bool trackFailure = true}) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty || isSending.value) return false;
    if (trimmedText.length > maxMessageLength) {
      if (!isClosed) {
        AppSnackbar.show(
          'Message Too Long',
          'Messages must be $maxMessageLength characters or fewer.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.red.shade600,
          colorText: Colors.white,
        );
      }
      return false;
    }

    final chatId = _chatId;
    final partnerId = _partnerId;
    if (chatId == null || partnerId == null) return false;

    isSending.value = true;
    bool sendingReleased = false;
    String? senderId;
    int? tempId;
    try {
      final user = supabase.auth.currentUser;
      if (user == null) return false;
      senderId = user.id;

      if (trackFailure && !isClosed) {
        tempId = _tempIdCounter--;
        messages.insert(
          0,
          MessageModel(
            id: tempId,
            chatId: chatId,
            senderId: senderId,
            content: trimmedText,
            createdAt: DateTime.now(),
            isSeen: false,
          ),
        );
      }

      final inserted = await supabase
          .from('messages')
          .insert({
            'chat_id': chatId,
            'sender_id': senderId,
            'content': trimmedText,
            'is_seen': false,
          })
          .select()
          .single()
          .timeout(_timeout);

      final savedMsg = MessageModel.fromJson(
        Map<String, dynamic>.from(inserted as Map),
      );
      if (!isClosed && _chatId == chatId) {
        if (tempId != null) {
          messages.removeWhere((m) => m.id == tempId);
        }
        mergeIncomingMessage(savedMsg, prepend: true);
      }

      // Release send lock immediately once persisted so slow FCM never blocks sending.
      isSending.value = false;
      sendingReleased = true;

      // Notify partner without failing a saved message.
      String myName = "Someone";
      if (Get.isRegistered<AuthController>()) {
        final authUser = Get.find<AuthController>().user.value;
        if (authUser?.fullName?.isNotEmpty == true) {
          myName = authUser!.fullName!;
        }
      }

      // Send privacy-safe push preview (never expose plaintext message content
      // inside FCM payloads or device lockscreens; body stays inside Postgres RLS).
      final safeBody = buildPrivacySafePushBody(myName);
      unawaited(
        FcmService.sendNotification(
          receiverId: partnerId,
          title: myName,
          body: safeBody,
          type: "chat",
          extraData: {
            'chat_id': chatId,
            'sender_name': myName,
          },
        ).then<void>(
          (_) {},
          onError: (Object e) {
            debugPrint("Chat FCM notification failed: $e");
          },
        ),
      );

      return true;
    } catch (e) {
      debugPrint("SendMessage error: $e");
      if (!isClosed && _chatId == chatId) {
        if (tempId != null) {
          messages.removeWhere((m) => m.id == tempId);
        }
        if (trackFailure) {
          failedMessages.insert(
            0,
            MessageModel(
              id: tempId ?? _tempIdCounter--,
              chatId: chatId,
              senderId: senderId ?? '',
              content: trimmedText,
              createdAt: DateTime.now(),
              isSeen: false,
            ),
          );
          _persistFailedMessages(chatId);
        }
        AppSnackbar.show(
          'Message Not Sent',
          'Please check your connection and try again.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.red.shade600,
          colorText: Colors.white,
        );
      }
      return false;
    } finally {
      if (!sendingReleased) {
        isSending.value = false;
      }
    }
  }

  /// Retries sending a previously failed message with an in-flight guard and
  /// a stable `client_message_id` UUID per failed bubble.
  ///
  /// Optional manual DB migration for server-side replay dedup:
  /// ```sql
  /// ALTER TABLE public.messages
  ///   ADD COLUMN IF NOT EXISTS client_message_id UUID UNIQUE;
  /// ```
  Future<bool> retryMessage(MessageModel failed) async {
    if (_retryingFailedIds.contains(failed.id)) return false;
    _retryingFailedIds.add(failed.id);
    // Preserve a stable UUID across retry attempts for this failed message.
    _clientMessageIds.putIfAbsent(failed.id, generateClientMessageId);
    try {
      final ok = await sendMessage(failed.content, trackFailure: false);
      if (ok) {
        _clientMessageIds.remove(failed.id);
        failedMessages.removeWhere((m) => m.id == failed.id);
        if (_chatId != null) {
          _persistFailedMessages(_chatId!);
        }
      }
      return ok;
    } finally {
      _retryingFailedIds.remove(failed.id);
    }
  }

  /// Exposes the assigned `client_message_id` for a failed message (testing).
  @visibleForTesting
  String? clientMessageIdFor(int tempId) => _clientMessageIds[tempId];

  /// Removes a failed message from the retry queue.
  void dismissFailedMessage(MessageModel failed) {
    _clientMessageIds.remove(failed.id);
    _retryingFailedIds.remove(failed.id);
    failedMessages.removeWhere((m) => m.id == failed.id);
    if (_chatId != null) {
      _persistFailedMessages(_chatId!);
    }
  }
}
