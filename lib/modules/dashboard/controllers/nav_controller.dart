import 'package:get/get.dart';

class NavController extends GetxController {
  // -----------------------------
  // BOTTOM NAV
  // -----------------------------
  final selectedIndex = 0.obs;

  /// Tracks whichever map tab (0 = Home, 2 = Location) currently owns the
  /// single active native GoogleMap surface. Visiting Chat (1) or Profile (3)
  /// keeps the last map tab mounted (with animations/updates paused) to avoid
  /// unnecessary map recreation while guaranteeing at most ONE active surface.
  final activeMapTab = 0.obs;

  Worker? _tabWorker;

  @override
  void onInit() {
    super.onInit();
    _tabWorker?.dispose();
    _tabWorker = ever<int>(selectedIndex, _syncActiveMapTab);
  }

  void _syncActiveMapTab(int index) {
    if (index == 0 || index == 2) {
      activeMapTab.value = index;
    }
  }

  void changeTab(int index) {
    selectedIndex.value = index;
    _syncActiveMapTab(index);
  }

  @override
  void onClose() {
    _tabWorker?.dispose();
    super.onClose();
  }

  // -----------------------------
  // CARE RECEIVER STATE
  // -----------------------------
  final linkedReceiverId = "".obs;
  final isLoading = true.obs;

  /// Call this when receiver is resolved
  void setReceiver(String receiverId) {
    linkedReceiverId.value = receiverId;
    isLoading.value = false;
  }

  /// Call this when caregiver has no receiver
  void clearReceiver() {
    linkedReceiverId.value = "";
    isLoading.value = false;
  }

  /// Optional: when reloading receiver
  void startLoading() {
    isLoading.value = true;
  }

  /// Reset navigation state back to default
  void reset() {
    selectedIndex.value = 0;
    activeMapTab.value = 0;
    linkedReceiverId.value = "";
    isLoading.value = true;
  }
}
