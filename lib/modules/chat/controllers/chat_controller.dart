import 'dart:async';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../app/utils/app_snackbar.dart';
import '../../../core/models/message_model.dart';
import '../../../core/services/cache_service.dart';
import '../../../core/services/fcm_service.dart';
import '../../auth/controllers/auth_controller.dart';
import '../../dashboard/controllers/nav_controller.dart';

class ChatController extends GetxController {
  /// Tracks active tagged ChatController IDs so logout cleanup can close all of them.
  static final Set<String> activeChatIds = <String>{};

  /// Tracks the currently visible chat ID inside MainScaffold tab 1 for banner suppression.
  static String? currentlyVisibleChatId;
  static String? _pausedVisibleChatId;
  static bool isAppPaused = false;

  static const int pageSize = 50;
  static const int maxMessageLength = 4000;
  static const Duration _timeout = Duration(seconds: 15);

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

  /// Called when the app returns to foreground to restore active chat visibility.
  static void handleAppResumed() {
    isAppPaused = false;
    final prev = _pausedVisibleChatId;
    _pausedVisibleChatId = null;
    if (prev == null || !activeChatIds.contains(prev)) return;
    final isTabVisible = !Get.isRegistered<NavController>() ||
        Get.find<NavController>().selectedIndex.value == 1;
    if (isTabVisible) {
      currentlyVisibleChatId = prev;
      if (Get.isRegistered<ChatController>(tag: prev)) {
        final ctrl = Get.find<ChatController>(tag: prev);
        if (ctrl._channel == null) {
          ctrl.resumeRealtime();
        }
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

  String? get activeChatId => _chatId;

  RealtimeChannel? _channel;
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
      if (currentlyVisibleChatId == _chatId) {
        currentlyVisibleChatId = null;
      }
      messages.clear();
      failedMessages.clear();
      hasMoreMessages.value = true;
    }

    _chatId = chatId;
    _partnerId = partnerId;
    this.partnerName.value = partnerName;
    this.partnerImage.value = partnerImage;
    activeChatIds.add(chatId);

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
    final scope = (uid != null && uid.isNotEmpty) ? uid : 'anonymous';
    return CacheService.userKey(scope, 'failed_messages:$chatId');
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

  void resumeRealtime() {
    if (_chatId == null) return;
    if (_channel != null) return;
    debugPrint(
        "🔌 [ChatController] Re-subscribing to Realtime channel: chat:$_chatId");
    _loadMessages();
    _subscribe();
    _markMessagesAsSeen();
  }

  @override
  void onClose() {
    _navWorker?.dispose();
    unsubscribeRealtime();
    if (_chatId != null) {
      activeChatIds.remove(_chatId);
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
      hasMoreMessages.value = loaded.length >= pageSize;
    } catch (e) {
      debugPrint("Load messages error: $e");
    } finally {
      if (!isClosed) {
        loading.value = false;
      }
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
      await supabase
          .from('messages')
          .update({'is_seen': true})
          .eq('chat_id', chatId)
          .eq('sender_id', partnerId)
          .eq('is_seen', false)
          .timeout(_timeout);
    } catch (e) {
      debugPrint("Mark messages seen error: $e");
    }
  }

  void _subscribe() {
    final chatId = _chatId;
    if (chatId == null) return;
    unsubscribeRealtime();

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
          if (isClosed || _chatId != chatId) return;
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
          if (isClosed || _chatId != chatId) return;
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
        if (isClosed || _chatId != chatId) return;
        if (status == RealtimeSubscribeStatus.channelError ||
            status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.closed) {
          debugPrint(
            '⚠️ [ChatController] chat:$chatId status=$status err=$error',
          );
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

      unawaited(
        FcmService.sendNotification(
          receiverId: partnerId,
          title: myName,
          body: trimmedText,
          type: "chat",
          extraData: {
            'chat_id': chatId,
            'sender_name': myName,
            'message': trimmedText,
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

  /// Retries sending a previously failed message.
  Future<bool> retryMessage(MessageModel failed) async {
    final ok = await sendMessage(failed.content, trackFailure: false);
    if (ok) {
      failedMessages.removeWhere((m) => m.id == failed.id);
      if (_chatId != null) {
        _persistFailedMessages(_chatId!);
      }
    }
    return ok;
  }

  /// Removes a failed message from the retry queue.
  void dismissFailedMessage(MessageModel failed) {
    failedMessages.removeWhere((m) => m.id == failed.id);
    if (_chatId != null) {
      _persistFailedMessages(_chatId!);
    }
  }
}
