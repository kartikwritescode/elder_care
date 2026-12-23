import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:vibration/vibration.dart';
import 'native_alarm_service.dart';

class EmergencyAlertService {
  static final AudioPlayer _player = AudioPlayer();
  static bool _isPlaying = false;
  static int _triggerGen = 0;
  static Timer? _autoStopTimer;

  static const Duration maxAlertDuration = Duration(minutes: 2);

  static Future<void> trigger() async {
    if (_isPlaying) {
      debugPrint("🚨 Emergency alert already active; skipping duplicate trigger");
      return;
    }
    _isPlaying = true;
    final gen = ++_triggerGen;
    debugPrint("🚨 Emergency alert triggered");

    _autoStopTimer?.cancel();
    _autoStopTimer = Timer(maxAlertDuration, () {
      debugPrint("🚨 Emergency alert auto-stopped after max duration");
      unawaited(stop());
    });

    // If native AlarmService is already ringing SOS (e.g., FCM arrived before
    // Realtime), keep AlarmService as the single siren owner instead of starting
    // a competing audioplayers siren.
    final nativeSosActive = await NativeAlarmService.isAlarmActive(alarmId: 'SOS');
    if (gen != _triggerGen || !_isPlaying) return;
    if (nativeSosActive) {
      debugPrint("🚨 Native AlarmService already ringing SOS; skipping duplicate audioplayers siren");
      return;
    }

    await NativeAlarmService.setForegroundSosActive(true);
    if (gen != _triggerGen || !_isPlaying) {
      await NativeAlarmService.setForegroundSosActive(false);
      return;
    }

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
      if (gen != _triggerGen || !_isPlaying) return;
      await _player.stop();
      if (gen != _triggerGen || !_isPlaying) return;
      await _player.setReleaseMode(ReleaseMode.loop);
      if (gen != _triggerGen || !_isPlaying) return;
      await _player.play(
        AssetSource('sounds/emergency.mp3'),
        volume: 1.0,
      );
    } catch (e) {
      debugPrint("⚠️ EmergencyAlertService audio error: $e");
    }

    if (gen != _triggerGen || !_isPlaying) return;
    try {
      if (await Vibration.hasVibrator() == true) {
        if (gen != _triggerGen || !_isPlaying) return;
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
    _triggerGen++;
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

    await NativeAlarmService.setForegroundSosActive(false);
    await NativeAlarmService.stopActiveAlarm(alarmId: 'SOS');
  }

  static bool get isPlaying => _isPlaying;
}
