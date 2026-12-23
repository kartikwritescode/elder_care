import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

class SoundUtils {
  static AudioPlayer? _player;

  static Future<void> playDone() async {
    final completer = Completer<void>();
    final timer = Timer(const Duration(seconds: 2), () {
      if (!completer.isCompleted) {
        debugPrint('SoundUtils.playDone timed out');
        completer.complete();
      }
    });
    runZonedGuarded(() async {
      try {
        final player = _player ??= AudioPlayer();
        await player.play(AssetSource('sounds/success.m4a'));
      } catch (e) {
        debugPrint('SoundUtils.playDone skipped: $e');
      } finally {
        timer.cancel();
        if (!completer.isCompleted) completer.complete();
      }
    }, (error, _) {
      timer.cancel();
      debugPrint('SoundUtils.playDone async error skipped: $error');
      if (!completer.isCompleted) completer.complete();
    });
    return completer.future;
  }
}
