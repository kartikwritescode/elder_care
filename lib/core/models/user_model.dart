class UserModel {
  final String id;
  String? fullName;
  String? email;
  String? role;
  String? phone;
  String? careId;
  String? activeDeviceId;
  DateTime? createdAt;
  String? profileImage;

  UserModel({
    required this.id,
    this.phone,
    this.fullName,
    this.email,
    this.role,
    this.careId,
    this.activeDeviceId,
    this.createdAt,
    this.profileImage,
  });

  factory UserModel.fromJson(Map<String, dynamic> json) {
    final rawCreatedAt = json['created_at']?.toString();
    return UserModel(
      id: (json['id'] ?? '').toString(),
      fullName: json['full_name']?.toString(),
      email: json['email']?.toString(),
      role: json['role']?.toString(),
      phone: json['phone']?.toString(),
      careId: json['care_id']?.toString(),
      activeDeviceId: json['active_device_id']?.toString(),
      createdAt: rawCreatedAt != null ? DateTime.tryParse(rawCreatedAt) : null,
      profileImage: json['profile_image']?.toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      "id": id,
      "full_name": fullName,
      "email": email,
      "phone": phone,
      "role": role,
      "care_id": careId,
      "active_device_id": activeDeviceId,
      "created_at": createdAt?.toUtc().toIso8601String(),
      "profile_image": profileImage,
    };
  }
}
