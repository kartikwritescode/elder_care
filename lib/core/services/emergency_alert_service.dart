import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:vibration/vibration.dart';

class EmergencyAlertService {
  static final AudioPlayer _player = AudioPlayer();
  static bool _isPlaying = false;
  static Timer? _autoStopTimer;

  static const Duration maxAlertDuration = Duration(minutes: 2);

  static Future<void> trigger() async {
    if (_isPlaying) {
      debugPrint("🚨 Emergency alert already active; skipping duplicate trigger");
      return;
    }
    _isPlaying = true;
    debugPrint("🚨 Emergency alert triggered");

    _autoStopTimer?.cancel();
    _autoStopTimer = Timer(maxAlertDuration, () {
      debugPrint("🚨 Emergency alert auto-stopped after max duration");
      unawaited(stop());
    });

    try {
      await _player.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            isSpeakerphoneOn: true,
            stayAwake: true,
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.alarm,
            audioFocus: AndroidAudioFocus.gainTransientMayDuck,
          ),
          iOS: AudioContextIOS(
            category: AVAudioSessionCategory.playback,
            options: const {
              AVAudioSessionOptions.mixWithOthers,
            },
          ),
        ),
      );
      await _player.stop();
      await _player.setReleaseMode(ReleaseMode.loop);
      await _player.play(
        AssetSource('sounds/emergency.mp3'),
        volume: 1.0,
      );
    } catch (e) {
      debugPrint("⚠️ EmergencyAlertService audio error: $e");
    }

    try {
      if (await Vibration.hasVibrator() == true) {
        await Vibration.vibrate(
          pattern: [0, 1000, 500, 1000, 500, 1000],
          repeat: 0,
        );
      }
    } catch (e) {
      debugPrint("⚠️ EmergencyAlertService vibration error: $e");
    }
  }

  static Future<void> stop() async {
    _autoStopTimer?.cancel();
    _autoStopTimer = null;
    _isPlaying = false;

    try {
      await _player.stop();
    } catch (e) {
      debugPrint("⚠️ EmergencyAlertService stop audio error: $e");
    }

    try {
      await Vibration.cancel();
    } catch (e) {
      debugPrint("⚠️ EmergencyAlertService cancel vibration error: $e");
    }
  }

  static bool get isPlaying => _isPlaying;
}
