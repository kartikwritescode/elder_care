import 'package:elder_care/app/utils/app_snackbar.dart';
import 'package:elder_care/app/utils/phone_call.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../../app/widgets/app_cached_image.dart';

import '../controllers/chat_controller.dart';
import '../widgets/chat_bubble.dart';
import '../../auth/controllers/auth_controller.dart';

class ChatScreen extends StatefulWidget {
  final String chatId;
  final String partnerId;
  final String partnerName;
  final String? partnerImage;
  final String? partnerPhone;
  final double keyboardInset;
  final Future<bool> Function(String phone)? callContact;
  const ChatScreen({
    super.key,
    required this.chatId,
    required this.partnerId,
    required this.partnerName,
    this.partnerImage,
    this.partnerPhone,
    required this.keyboardInset,
    this.callContact,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late ChatController controller;
  final AuthController authController = Get.find<AuthController>();
  final TextEditingController textController = TextEditingController();
  final ScrollController scrollController = ScrollController();
  Worker? _messageWorker;
  int _previousLength = 0;

  @override
  void initState() {
    super.initState();
    scrollController.addListener(_onScroll);
    _attachController();
  }

  @override
  void didUpdateWidget(covariant ChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatId != widget.chatId ||
        oldWidget.partnerId != widget.partnerId ||
        oldWidget.partnerName != widget.partnerName ||
        oldWidget.partnerImage != widget.partnerImage) {
      _messageWorker?.dispose();
      _messageWorker = null;
      if (oldWidget.chatId != widget.chatId &&
          Get.isRegistered<ChatController>(tag: oldWidget.chatId)) {
        Get.delete<ChatController>(tag: oldWidget.chatId);
      }
      _previousLength = 0;
      _attachController();
    }
  }

  void _attachController() {
    controller = Get.isRegistered<ChatController>(tag: widget.chatId)
        ? Get.find<ChatController>(tag: widget.chatId)
        : Get.put(ChatController(), tag: widget.chatId);

    controller.initChat(
      chatId: widget.chatId,
      partnerId: widget.partnerId,
      partnerName: widget.partnerName,
      partnerImage: widget.partnerImage,
    );

    _messageWorker = ever(controller.messages, (list) {
      if (list.length > _previousLength) {
        if (_isNearBottom() ||
            (list.isNotEmpty &&
                list.first.senderId == authController.user.value?.id)) {
          _scrollToBottom();
        }
      }
      _previousLength = list.length;
    });
  }

  void _onScroll() {
    if (!scrollController.hasClients) return;
    if (scrollController.position.pixels >=
        scrollController.position.maxScrollExtent - 200) {
      controller.loadMoreMessages();
    }
  }

  bool _isNearBottom() {
    if (!scrollController.hasClients) return true;
    return scrollController.offset < 100;
  }

  @override
  void dispose() {
    scrollController.removeListener(_onScroll);
    _messageWorker?.dispose();
    scrollController.dispose();
    textController.dispose();
    if (Get.isRegistered<ChatController>(tag: widget.chatId)) {
      Get.delete<ChatController>(tag: widget.chatId);
    }
    super.dispose();
  }

  void _scrollToBottom() {
    if (!scrollController.hasClients) return;

    scrollController.animateTo(
      0.0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Scaffold(
      resizeToAvoidBottomInset: true,
      extendBody: false,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: Colors.white,
        titleSpacing: 0,
        title: Obx(
          () => Row(
            children: [
              SizedBox(width: size.width * 0.05),
              AppCachedAvatar(
                radius: 20,
                imageUrl: controller.partnerImage.value,
                backgroundColor: Colors.teal.shade100,
                iconColor: Colors.teal,
              ),
              SizedBox(width: size.width * 0.05),
              Expanded(
                child: Text(
                  controller.partnerName.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.nunito(
                    fontWeight: FontWeight.w800,
                    fontSize: 17,
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: 'Call contact',
            icon: const Icon(Icons.call),
            onPressed: () async {
              final phone = widget.partnerPhone?.trim() ?? '';
              if (phone.isEmpty) {
                AppSnackbar.show(
                  "Call Unavailable",
                  "No phone number linked for this contact.",
                  context: context,
                );
                return;
              }
              final launcher = widget.callContact ?? makePhoneCall;
              final launched = await launcher(phone);
              if (!launched && context.mounted) {
                AppSnackbar.show(
                  "Call Unavailable",
                  "Could not open the phone dialer for this contact.",
                  context: context,
                );
              }
            },
          ),
          IconButton(
            tooltip: 'More options',
            icon: const Icon(Icons.more_vert),
            onPressed: () {},
          ),
        ],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFFEAF4F2), Color(0xFFFDFBF8)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: Obx(() {
          if (controller.loading.value) {
            return const Center(child: ShieldSilkDrawLoader(size: 76));
          }

          return Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    _chatBackground(),
                    ListView.builder(
                      controller: scrollController,
                      reverse: true,
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      padding: EdgeInsets.symmetric(
                        vertical: size.height * 0.01,
                      ),
                      itemCount: controller.messages.length +
                          (controller.isLoadingMore.value ? 1 : 0),
                      itemBuilder: (_, i) {
                        if (i == controller.messages.length) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(vertical: 12),
                            child: Center(
                              child: ShieldSilkDrawLoader(size: 32),
                            ),
                          );
                        }

                        final msg = controller.messages[i];
                        final isMe =
                            msg.senderId == authController.user.value?.id;

                        final currentDate = msg.createdAt;
                        final olderDate = i < controller.messages.length - 1
                            ? controller.messages[i + 1].createdAt
                            : null;

                        final showDateSeparator = olderDate == null ||
                            !_isSameDay(currentDate, olderDate);

                        return Column(
                          children: [
                            if (showDateSeparator)
                              _buildDateSeparator(currentDate),
                            ChatBubble(
                              message: msg.content,
                              isMe: isMe,
                              time: msg.createdAt,
                              isSeen: isMe ? msg.isSeen : false,
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),

              /// Failed message retry strip (shown only when a send fails)
              if (controller.failedMessages.isNotEmpty)
                Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: size.width * 0.04,
                    vertical: 4,
                  ),
                  child: Column(
                    children: controller.failedMessages.map((failed) {
                      return Container(
                        margin: const EdgeInsets.only(bottom: 4),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.red.shade200),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline,
                              size: 16,
                              color: Colors.red.shade600,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                failed.content,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.nunito(
                                  fontSize: 13,
                                  color: Colors.red.shade900,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => controller.retryMessage(failed),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                              ),
                              child: const Text('Retry'),
                            ),
                            IconButton(
                              tooltip: 'Dismiss failed message',
                              icon: const Icon(Icons.close, size: 18),
                              constraints: const BoxConstraints(
                                minWidth: 48,
                                minHeight: 48,
                              ),
                              onPressed: () =>
                                  controller.dismissFailedMessage(failed),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                ),

              _inputBar(size),
            ],
          );
        }),
      ),
    );
  }

  Widget _inputBar(Size size) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          size.width * 0.04,
          size.height * 0.004,
          size.width * 0.04,
          size.height * 0.015,
        ),
        child: Material(
          elevation: 10,
          borderRadius: BorderRadius.circular(size.width * 0.07),
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: size.width * 0.03,
              vertical: size.height * 0.006,
            ),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(size.width * 0.07),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: textController,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: "Type a message…",
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                  ),
                ),
                SizedBox(width: size.width * 0.02),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  child: CircleAvatar(
                    radius: (size.width * 0.055).clamp(24.0, 28.0),
                    backgroundColor: const Color(0xFF7AB7A7),
                    child: IconButton(
                      tooltip: 'Send message',
                      icon: Icon(
                        Icons.send_rounded,
                        size: (size.width * 0.05).clamp(20.0, 24.0),
                        color: Colors.white,
                      ),
                      onPressed: () async {
                        final text = textController.text.trim();
                        if (text.isEmpty) return;

                        final sent = await controller.sendMessage(text);
                        if (sent && mounted) {
                          textController.clear();
                          _scrollToBottom();
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Widget _chatBackground() {
  return Positioned.fill(
    child: Opacity(
      opacity: 0.3,
      child: Image.asset(
        'assets/images/chat_bgg.png',
        fit: BoxFit.cover,
        cacheWidth: 720,
      ),
    ),
  );
}

bool _isSameDay(DateTime a, DateTime b) {
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

Widget _buildDateSeparator(DateTime date) {
  final now = DateTime.now();
  String label;

  if (_isSameDay(date, now)) {
    label = "Today";
  } else if (_isSameDay(date, now.subtract(const Duration(days: 1)))) {
    label = "Yesterday";
  } else {
    label = "${date.day}/${date.month}/${date.year}";
  }

  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.grey.shade200,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: Colors.grey.shade600,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
}
