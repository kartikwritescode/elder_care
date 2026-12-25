import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../app/widgets/eldercare_loaders.dart';
import '../../../core/repositories/user_repository.dart';
import '../../../core/services/cache_service.dart';
import '../../auth/controllers/auth_controller.dart';
import '../../dashboard/controllers/nav_controller.dart';
import 'chat_screen.dart';

class DirectChatScreen extends StatefulWidget {
  const DirectChatScreen({super.key});

  @override
  State<DirectChatScreen> createState() => _DirectChatScreenState();
}

class _DirectChatScreenState extends State<DirectChatScreen> {
  bool _isActivated = false;

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<NavController>()) {
      _isActivated = true;
    }

    return Obx(() {
      if (!_isActivated && Get.isRegistered<NavController>()) {
        if (Get.find<NavController>().selectedIndex.value == 1) {
          _isActivated = true;
        }
      }
      if (!_isActivated) {
        return const SizedBox.shrink();
      }

      final controller = Get.isRegistered<DirectChatResolverController>()
          ? Get.find<DirectChatResolverController>()
          : Get.put(DirectChatResolverController());

      if (controller.isLoading.value) {
        return const Center(child: ShieldSilkDrawLoader(size: 76));
      }

      if (controller.error.value != null) {
        return Center(child: Text(controller.error.value!));
      }

      final cid = controller.chatId.value;
      final pid = controller.partnerId.value;
      final pname = controller.partnerName.value;
      if (cid == null || pid == null || pname == null) {
        return const Center(child: Text("No care partner linked yet."));
      }

      final keyboardInset = MediaQuery.of(context).viewInsets.bottom;
      return ChatScreen(
        chatId: cid,
        partnerId: pid,
        partnerName: pname,
        partnerImage: controller.partnerImage.value,
        partnerPhone: controller.partnerPhone.value,
        keyboardInset: keyboardInset,
      );
    });
  }
}

class DirectChatResolverController extends GetxController {
  final SupabaseClient? _supabase;
  SupabaseClient get supabase => _supabase ?? Supabase.instance.client;

  DirectChatResolverController({SupabaseClient? supabase}) : _supabase = supabase;

  AuthController? get auth =>
      Get.isRegistered<AuthController>() ? Get.find<AuthController>() : null;

  final isLoading = true.obs;
  final error = RxnString();

  final partnerName = RxnString();
  final partnerImage = RxnString();
  final partnerPhone = RxnString();
  final chatId = RxnString();
  final partnerId = RxnString();
  Worker? _receiverWorker;
  int _resolveGeneration = 0;

  @override
  void onInit() {
    super.onInit();
    if (Get.isRegistered<NavController>()) {
      _receiverWorker = ever<String>(
        Get.find<NavController>().linkedReceiverId,
        (_) {
          if (!isClosed) resolve();
        },
      );
    }
    resolve();
  }

  @override
  void onClose() {
    _receiverWorker?.dispose();
    _receiverWorker = null;
    super.onClose();
  }

  void _clearResolved() {
    partnerId.value = null;
    partnerName.value = null;
    partnerImage.value = null;
    partnerPhone.value = null;
    chatId.value = null;
  }

  String _cacheKeyFor(String myId, String? selectedReceiverId) {
    if (selectedReceiverId != null && selectedReceiverId.isNotEmpty) {
      return CacheService.userKey(myId, 'direct_chat_info:$selectedReceiverId');
    }
    return CacheService.userKey(myId, 'direct_chat_info');
  }

  Future<void> resolve() async {
    final gen = ++_resolveGeneration;
    final me = auth?.user.value;
    if (me == null) {
      _clearResolved();
      error.value = "User not authenticated.";
      isLoading.value = false;
      return;
    }
    final myId = me.id;
    final preferredReceiverId = (me.role == 'caregiver' &&
            Get.isRegistered<NavController>() &&
            Get.find<NavController>().linkedReceiverId.value.isNotEmpty)
        ? Get.find<NavController>().linkedReceiverId.value
        : null;
    final cacheKey = _cacheKeyFor(myId, preferredReceiverId);

    // 1. Load cached chat metadata scoped to the selected partner for instant display
    final cached = CacheService.instance.get<Map<String, dynamic>>(
      cacheKey,
      fromJson: (json) => Map<String, dynamic>.from(json as Map),
    );

    if (cached != null) {
      final data = cached.data;
      partnerId.value = data['partnerId']?.toString();
      partnerName.value = data['partnerName']?.toString();
      partnerImage.value = data['partnerImage']?.toString();
      partnerPhone.value = data['partnerPhone']?.toString();
      chatId.value = data['chatId']?.toString();
      if (partnerId.value != null && chatId.value != null) {
        isLoading.value = false;
      }
    } else {
      isLoading.value = true;
    }

    try {
      // 2. Fetch linked partner (respecting caregiver's selected receiver)
      final links = me.role == 'receiver'
          ? await supabase
              .from('care_links')
              .select('caregiver_id')
              .eq('receiver_id', myId)
              .limit(1)
              .timeout(const Duration(seconds: 15))
          : (preferredReceiverId != null
              ? await supabase
                  .from('care_links')
                  .select('receiver_id')
                  .eq('caregiver_id', myId)
                  .eq('receiver_id', preferredReceiverId)
                  .limit(1)
                  .timeout(const Duration(seconds: 15))
              : await supabase
                  .from('care_links')
                  .select('receiver_id')
                  .eq('caregiver_id', myId)
                  .limit(1)
                  .timeout(const Duration(seconds: 15)));

      if (gen != _resolveGeneration || isClosed) return;

      if (links.isEmpty) {
        // Clear stale cached partner/chat so unlinked accounts can never stay open.
        await CacheService.instance.remove(cacheKey);
        await CacheService.instance.remove(
          CacheService.userKey(myId, 'direct_chat_info'),
        );
        _clearResolved();
        error.value = "No care partner linked yet.";
        return;
      }

      final resolvedPartnerId = (me.role == 'receiver'
              ? links.first['caregiver_id']
              : links.first['receiver_id'])
          ?.toString();

      if (resolvedPartnerId == null || resolvedPartnerId.isEmpty) {
        await CacheService.instance.remove(cacheKey);
        _clearResolved();
        error.value = "No care partner linked yet.";
        return;
      }

      partnerId.value = resolvedPartnerId;

      // 3. Fetch partner profile via safe RPC (never reads email/care_id/fcm_token)
      final userRepo = Get.isRegistered<UserRepository>()
          ? Get.find<UserRepository>()
          : UserRepository(supabase: supabase);
      final partner = await userRepo.getLinkedPartnerProfile(resolvedPartnerId);
      if (gen != _resolveGeneration || isClosed) return;

      if (partner != null) {
        partnerName.value = partner.fullName ?? 'Care Partner';
        partnerImage.value = partner.profileImage;
        partnerPhone.value = partner.phone;
      } else {
        partnerName.value ??= 'Care Partner';
      }

      // 4. Atomically resolve (or create) direct chat via `get_direct_chat` RPC
      final rpcResult = await supabase.rpc(
        'get_direct_chat',
        params: {
          'user_a': myId,
          'user_b': resolvedPartnerId,
        },
      ).timeout(const Duration(seconds: 15));
      if (gen != _resolveGeneration || isClosed) return;

      String? resolvedChatId;
      if (rpcResult is String && rpcResult.isNotEmpty) {
        resolvedChatId = rpcResult;
      } else if (rpcResult is Map && rpcResult['chat_id'] != null) {
        resolvedChatId = rpcResult['chat_id'].toString();
      } else if (rpcResult is List && rpcResult.isNotEmpty) {
        final first = rpcResult.first;
        if (first is Map && first['chat_id'] != null) {
          resolvedChatId = first['chat_id'].toString();
        } else if (first is String && first.isNotEmpty) {
          resolvedChatId = first;
        }
      }

      if (resolvedChatId == null || resolvedChatId.isEmpty) {
        if (chatId.value == null) {
          error.value = "Could not load chat. Please try again.";
        }
        return;
      }

      chatId.value = resolvedChatId;
      error.value = null;

      // 5. Persist resolved direct chat info scoped to this receiver/partner
      await CacheService.instance.set(cacheKey, {
        'partnerId': partnerId.value,
        'partnerName': partnerName.value,
        'partnerImage': partnerImage.value,
        'partnerPhone': partnerPhone.value,
        'chatId': chatId.value,
      });
    } catch (e) {
      debugPrint("DirectChatResolverController.resolve error: $e");
      if (gen == _resolveGeneration && !isClosed && chatId.value == null) {
        error.value = "Could not load chat. Please try again.";
      }
    } finally {
      if (gen == _resolveGeneration && !isClosed) {
        isLoading.value = false;
      }
    }
  }
}
