import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/config/app_config.dart';

/// Server-signed Cloudinary destroy parameters returned by `cloudinary-sign`.
class CloudinaryDeleteSignature {
  final String cloudName;
  final String apiKey;
  final int timestamp;
  final String publicId;
  final String signature;

  const CloudinaryDeleteSignature({
    required this.cloudName,
    required this.apiKey,
    required this.timestamp,
    required this.publicId,
    required this.signature,
  });

  factory CloudinaryDeleteSignature.fromJson(Map<String, dynamic> json) {
    final cloudName = json['cloud_name'];
    final apiKey = json['api_key'];
    final timestamp = json['timestamp'];
    final publicId = json['public_id'];
    final signature = json['signature'];

    if (cloudName is! String ||
        apiKey is! String ||
        timestamp is! num ||
        publicId is! String ||
        signature is! String) {
      throw const FormatException('Invalid cloudinary-sign delete payload');
    }

    return CloudinaryDeleteSignature(
      cloudName: cloudName,
      apiKey: apiKey,
      timestamp: timestamp.toInt(),
      publicId: publicId,
      signature: signature,
    );
  }
}

class CloudinaryService {
  static const _cloudName = AppConfig.cloudName;
  static const Duration _timeout = Duration(seconds: 20);
  static const int maxFileSizeBytes = 10 * 1024 * 1024; // 10 MB
  static const Set<String> allowedExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
  };

  /// Validates file existence, allowed image extension, and max size before upload.
  /// Returns an error message when invalid, or `null` if valid.
  static String? validateImageFile(File imageFile) {
    if (!imageFile.existsSync()) {
      return 'Selected image file could not be found.';
    }
    final lowerPath = imageFile.path.toLowerCase();
    final hasAllowedExt = allowedExtensions.any(lowerPath.endsWith);
    if (!hasAllowedExt) {
      return 'Only JPG, PNG, and WEBP images are supported.';
    }
    final length = imageFile.lengthSync();
    if (length <= 0) {
      return 'Selected image file is empty.';
    }
    if (length > maxFileSizeBytes) {
      return 'Image must be 10 MB or smaller.';
    }
    return null;
  }

  static SupabaseClient get _supabase => Supabase.instance.client;

  /// Extract public_id ONLY from valid Cloudinary URLs belonging to this cloud.
  /// Preserves folder prefixes and ignores third-party URLs (e.g., DiceBear).
  static String? extractPublicId(String? url) {
    if (url == null || url.isEmpty) return null;
    try {
      final uri = Uri.parse(url);
      if (uri.scheme != 'https' || uri.host != 'res.cloudinary.com') {
        return null;
      }
      final segments = uri.pathSegments;
      if (segments.isEmpty || segments.first != _cloudName) return null;

      final uploadIdx = segments.indexOf('upload');
      if (uploadIdx == -1 || uploadIdx + 1 >= segments.length) return null;

      final afterUpload = segments.sublist(uploadIdx + 1);
      // Skip optional version segment (e.g., v1712345678).
      final startIdx =
          RegExp(r'^v\d+$').hasMatch(afterUpload.first) ? 1 : 0;
      if (startIdx >= afterUpload.length) return null;

      final publicPath = afterUpload.sublist(startIdx).join('/');
      final dotIdx = publicPath.lastIndexOf('.');
      return dotIdx > 0 ? publicPath.substring(0, dotIdx) : publicPath;
    } catch (_) {
      return null;
    }
  }

  /// Requests a short-lived delete signature from the `cloudinary-sign` Edge Function.
  /// Call this before replacing a legacy avatar URL in `users.profile_image` so the
  /// server can verify ownership against the existing URL, then invoke
  /// [deleteWithSignature] only after the database update succeeds.
  static Future<CloudinaryDeleteSignature?> requestDeleteSignature(
    String publicId,
  ) async {
    if (publicId.isEmpty) return null;
    try {
      final response = await _supabase.functions
          .invoke(
            'cloudinary-sign',
            body: {
              'action': 'delete',
              'public_id': publicId,
            },
          )
          .timeout(_timeout);

      if (response.status != 200 || response.data is! Map) {
        debugPrint(
          'Cloudinary sign delete failed: HTTP ${response.status}',
        );
        return null;
      }

      return CloudinaryDeleteSignature.fromJson(
        Map<String, dynamic>.from(response.data as Map),
      );
    } catch (e) {
      debugPrint('CloudinaryService.requestDeleteSignature error: $e');
      return null;
    }
  }

  /// Executes a signed Cloudinary image destroy using parameters issued by
  /// [requestDeleteSignature].
  static Future<bool> deleteWithSignature(
    CloudinaryDeleteSignature signed,
  ) async {
    try {
      final uri = Uri.parse(
        'https://api.cloudinary.com/v1_1/${signed.cloudName}/image/destroy',
      );

      final res = await http
          .post(
            uri,
            body: {
              'public_id': signed.publicId,
              'api_key': signed.apiKey,
              'timestamp': signed.timestamp.toString(),
              'signature': signed.signature,
            },
          )
          .timeout(_timeout);

      if (res.statusCode == 200) {
        final data = jsonDecode(res.body);
        final result = data is Map ? data['result'] : null;
        if (result == 'ok' || result == 'not found') {
          debugPrint('Cloudinary: Old image deleted → ${signed.publicId}');
          return true;
        }
      }

      debugPrint('Cloudinary delete failed: HTTP ${res.statusCode}');
      return false;
    } catch (e) {
      debugPrint('CloudinaryService.deleteWithSignature error: $e');
      return false;
    }
  }

  /// Deletes an owned image from Cloudinary using the `cloudinary-sign` Edge Function.
  static Future<bool> deleteImage(String publicId) async {
    final signed = await requestDeleteSignature(publicId);
    if (signed == null) return false;
    return deleteWithSignature(signed);
  }

  /// Uploads a File to Cloudinary using a server-issued signature from `cloudinary-sign`.
  /// Caller should execute deletion of the old asset ONLY after the new URL has been
  /// persisted to Supabase so failed DB updates never break avatars.
  static Future<String?> uploadImage(File imageFile) async {
    try {
      final validationError = validateImageFile(imageFile);
      if (validationError != null) {
        debugPrint('CloudinaryService.uploadImage rejected: $validationError');
        return null;
      }

      final signResponse = await _supabase.functions
          .invoke(
            'cloudinary-sign',
            body: {'action': 'upload'},
          )
          .timeout(_timeout);

      if (signResponse.status != 200 || signResponse.data is! Map) {
        debugPrint(
          'Cloudinary sign upload failed: HTTP ${signResponse.status}',
        );
        return null;
      }

      final signData = Map<String, dynamic>.from(signResponse.data as Map);
      final cloudName = signData['cloud_name'];
      final apiKey = signData['api_key'];
      final timestamp = signData['timestamp'];
      final folder = signData['folder'];
      final signature = signData['signature'];
      final publicId = signData['public_id'];
      final allowedFormats = signData['allowed_formats'];

      if (cloudName is! String ||
          apiKey is! String ||
          timestamp is! num ||
          folder is! String ||
          signature is! String) {
        debugPrint('Cloudinary sign upload returned invalid payload');
        return null;
      }

      final uri = Uri.parse(
        'https://api.cloudinary.com/v1_1/$cloudName/image/upload',
      );

      final request = http.MultipartRequest('POST', uri)
        ..fields['api_key'] = apiKey
        ..fields['timestamp'] = timestamp.toInt().toString()
        ..fields['folder'] = folder
        ..fields['signature'] = signature
        ..files.add(await http.MultipartFile.fromPath('file', imageFile.path));

      if (allowedFormats is String && allowedFormats.isNotEmpty) {
        request.fields['allowed_formats'] = allowedFormats;
      }
      if (publicId is String && publicId.isNotEmpty) {
        request.fields['public_id'] = publicId;
      }

      final streamedResponse = await request.send().timeout(_timeout);
      final status = streamedResponse.statusCode;
      final responseBody =
          await streamedResponse.stream.bytesToString().timeout(_timeout);

      if (status == 200 || status == 201) {
        final data = jsonDecode(responseBody);
        return data is Map ? data['secure_url'] as String? : null;
      } else {
        debugPrint('Cloudinary upload failed: HTTP $status');
        return null;
      }
    } catch (e) {
      debugPrint('CloudinaryService.uploadImage error: $e');
      return null;
    }
  }
}
