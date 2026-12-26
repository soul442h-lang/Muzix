import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

/// Connects the existing just_audio player to Android's native MediaSession.
/// This bridge does not create or own another audio player.
class NativeMediaSession {
  NativeMediaSession._();

  static const MethodChannel _channel = MethodChannel('muzix/native_media');
  static AudioPlayer? _player;
  static Future<void> Function(String action, [int? positionMs])? _commandHandler;
  static String? _lastPayloadKey;
  static bool _started = false;

  static Future<void> setEqualizer({
    required int audioSessionId,
    required bool enabled,
    required List<int> bands,
  }) async {
    try {
      await _channel.invokeMethod<void>('equalizer', {
        'audioSessionId': audioSessionId,
        'enabled': enabled,
        'bands': bands,
      });
    } on PlatformException {
      // Equalizer is optional; playback remains unaffected if unavailable.
    } on MissingPluginException {
      // Non-Android platforms do not expose the native equalizer.
    }
  }

  static void initialize(AudioPlayer player) {
    _player = player;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      final position = args is Map ? args['positionMs'] as int? : null;
      final handler = _commandHandler;
      if (handler != null) await handler(call.method, position);
    });
  }

  static void setCommandHandler(
    Future<void> Function(String action, [int? positionMs]) handler,
  ) {
    _commandHandler = handler;
  }

  static Future<void> _ensureStarted() async {
    if (_started) return;
    await _channel.invokeMethod<void>('start');
    _started = true;
  }

  static Future<void> update({
    required String title,
    required String artist,
    required String album,
    required int durationMs,
    required int positionMs,
    required bool playing,
    String? artworkUri,
  }) async {
    try {
      if (playing) await _ensureStarted();
      if (!_started) return;
      final safePosition = positionMs < 0 ? 0 : positionMs;
      final key = '$title|$artist|$album|$durationMs|'
          '${safePosition ~/ 1000}|$playing|${artworkUri ?? ''}';
      if (key == _lastPayloadKey) return;
      _lastPayloadKey = key;
      await _channel.invokeMethod<void>('update', <String, dynamic>{
        'title': title,
        'artist': artist,
        'album': album,
        'durationMs': durationMs,
        'positionMs': safePosition,
        'playing': playing,
        'artworkUri': artworkUri,
      });
    } on PlatformException {
      _started = false;
    } on MissingPluginException {
      _started = false;
    }
  }
}
