import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/models/message_model.dart';
import '../../../core/services/fcm_service.dart';
import '../../auth/controllers/auth_controller.dart';
import '../../dashboard/controllers/nav_controller.dart';

class ChatController extends GetxController {
  /// Tracks active tagged ChatController IDs so logout cleanup can close all of them.
  static final Set<String> activeChatIds = <String>{};

  /// Tracks the currently visible chat ID inside MainScaffold tab 1 for banner suppression.
  static String? currentlyVisibleChatId;

  static const int pageSize = 50;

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

    _loadMessages();
    _subscribe();
    _markMessagesAsSeen();
    _setupNavListener();
  }

  /// Inserts a message only if its [MessageModel.id] is not already present,
  /// preventing duplicates during reconnect replays or pagination overlap.
  @visibleForTesting
  bool mergeIncomingMessage(MessageModel msg, {bool prepend = true}) {
    if (messages.any((m) => m.id == msg.id)) return false;
    if (prepend) {
      messages.insert(0, msg);
    } else {
      messages.add(msg);
    }
    return true;
  }

  void _setupNavListener() {
    _navWorker?.dispose();
    if (Get.isRegistered<NavController>()) {
      final nav = Get.find<NavController>();
      _navWorker = ever<int>(nav.selectedIndex, (index) {
        if (index == 1) {
          currentlyVisibleChatId = _chatId;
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
          .limit(pageSize);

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

    final oldestCursor = messages.last.createdAt.toUtc().toIso8601String();
    isLoadingMore.value = true;

    try {
      final response = await supabase
          .from('messages')
          .select()
          .eq('chat_id', chatId)
          .lt('created_at', oldestCursor)
          .order('created_at', ascending: false)
          .limit(pageSize);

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
          .eq('is_seen', false);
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
      ..subscribe();
  }

  /// Sends a message and returns `true` only if the DB insert succeeded.
  /// On failure, appends to [failedMessages] so the user can retry with one tap.
  Future<bool> sendMessage(String text, {bool trackFailure = true}) async {
    final trimmedText = text.trim();
    if (trimmedText.isEmpty || isSending.value) return false;

    final chatId = _chatId;
    final partnerId = _partnerId;
    if (chatId == null || partnerId == null) return false;

    isSending.value = true;
    String? senderId;
    try {
      final user = supabase.auth.currentUser;
      if (user == null) return false;
      senderId = user.id;

      await supabase.from('messages').insert({
        'chat_id': chatId,
        'sender_id': senderId,
        'content': trimmedText,
        'is_seen': false,
      });

      // Notify partner without failing a saved message.
      String myName = "Someone";
      if (Get.isRegistered<AuthController>()) {
        final authUser = Get.find<AuthController>().user.value;
        if (authUser?.fullName?.isNotEmpty == true) {
          myName = authUser!.fullName!;
        }
      }

      try {
        await FcmService.sendNotification(
          receiverId: partnerId,
          title: myName,
          body: trimmedText,
          type: "chat",
          extraData: {
            'chat_id': chatId,
            'sender_name': myName,
            'message': trimmedText,
          },
        );
      } catch (e) {
        debugPrint("Chat FCM notification failed: $e");
      }

      return true;
    } catch (e) {
      debugPrint("SendMessage error: $e");
      if (trackFailure && !isClosed) {
        failedMessages.insert(
          0,
          MessageModel(
            id: _tempIdCounter--,
            chatId: chatId,
            senderId: senderId ?? '',
            content: trimmedText,
            createdAt: DateTime.now(),
            isSeen: false,
          ),
        );
      }
      if (!isClosed) {
        Get.snackbar(
          'Message Not Sent',
          'Please check your connection and try again.',
          snackPosition: SnackPosition.BOTTOM,
          backgroundColor: Colors.red.shade600,
          colorText: Colors.white,
        );
      }
      return false;
    } finally {
      isSending.value = false;
    }
  }

  /// Retries sending a previously failed message.
  Future<bool> retryMessage(MessageModel failed) async {
    final ok = await sendMessage(failed.content, trackFailure: false);
    if (ok) {
      failedMessages.removeWhere((m) => m.id == failed.id);
    }
    return ok;
  }

  /// Removes a failed message from the retry queue.
  void dismissFailedMessage(MessageModel failed) {
    failedMessages.removeWhere((m) => m.id == failed.id);
  }
}
