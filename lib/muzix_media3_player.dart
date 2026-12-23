import 'dart:async';
import 'package:flutter/services.dart';

enum ProcessingState { idle, loading, buffering, ready, completed }
enum LoopMode { off, one, all }

class PlayerState {
  final bool playing;
  final ProcessingState processingState;
  const PlayerState(this.playing, this.processingState);
}

/// Flutter-side controller for the single ExoPlayer hosted by
/// MuzixPlaybackService. The native MediaSession controls this same player.
class MuzixMedia3Player {
  static const MethodChannel _methods = MethodChannel('muzix/media3');
  static const EventChannel _events = EventChannel('muzix/media3/events');

  final _playerStates = StreamController<PlayerState>.broadcast();
  final _indices = StreamController<int?>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _durations = StreamController<Duration?>.broadcast();
  final _playbackEvents = StreamController<void>.broadcast();

  StreamSubscription<dynamic>? _eventSubscription;
  bool _initialized = false;
  bool _playing = false;
  bool _hasNext = false;
  bool _hasPrevious = false;
  bool _shuffle = false;
  int? _currentIndex;
  Duration _position = Duration.zero;
  Duration? _duration;
  ProcessingState _processingState = ProcessingState.idle;

  Stream<PlayerState> get playerStateStream => _playerStates.stream;
  Stream<int?> get currentIndexStream => _indices.stream;
  Stream<Duration> get positionStream => _positions.stream;
  Stream<Duration?> get durationStream => _durations.stream;
  Stream<void> get playbackEventStream => _playbackEvents.stream;

  bool get playing => _playing;
  bool get hasNext => _hasNext;
  bool get hasPrevious => _hasPrevious;
  int? get currentIndex => _currentIndex;
  Duration get position => _position;
  Duration? get duration => _duration;
  ProcessingState get processingState => _processingState;

  Future<void> initialize() async {
    if (_initialized) return;
    _eventSubscription = _events.receiveBroadcastStream().listen(
      _handleEvent,
      onError: (Object error, StackTrace stack) {
        _playbackEvents.addError(error, stack);
      },
    );
    await _methods.invokeMethod<void>('connect');
    _initialized = true;
    await _methods.invokeMethod<void>('getState');
  }

  void _handleEvent(dynamic raw) {
    if (raw is! Map) return;
    final event = Map<String, dynamic>.from(raw);
    final nextPlaying = event['playing'] == true;
    final nextIndex = (event['currentIndex'] as num?)?.toInt();
    final position = Duration(milliseconds: (event['positionMs'] as num?)?.toInt() ?? 0);
    final durationMs = (event['durationMs'] as num?)?.toInt() ?? -1;
    final duration = durationMs < 0 ? null : Duration(milliseconds: durationMs);
    final stateName = event['processingState']?.toString() ?? 'idle';
    final state = ProcessingState.values.firstWhere(
      (value) => value.name == stateName,
      orElse: () => ProcessingState.idle,
    );

    final stateChanged = _playing != nextPlaying || _processingState != state;
    final indexChanged = _currentIndex != nextIndex;
    final positionChanged = _position != position;
    final durationChanged = _duration != duration;
    _playing = nextPlaying;
    _currentIndex = nextIndex;
    _position = position;
    _duration = duration;
    _processingState = state;
    _hasNext = event['hasNext'] == true;
    _hasPrevious = event['hasPrevious'] == true;
    _shuffle = event['shuffle'] == true;

    if (stateChanged) _playerStates.add(PlayerState(_playing, _processingState));
    if (indexChanged) _indices.add(_currentIndex);
    if (positionChanged) _positions.add(_position);
    if (durationChanged) _durations.add(_duration);
    _playbackEvents.add(null);
  }

  Future<void> setQueue(
    List<Map<String, dynamic>> items, {
    required int initialIndex,
    Duration initialPosition = Duration.zero,
  }) async {
    await initialize();
    await _methods.invokeMethod<void>('setQueue', {
      'items': items,
      'initialIndex': initialIndex,
      'initialPositionMs': initialPosition.inMilliseconds,
    });
  }

  Future<void> play() async {
    await initialize();
    await _methods.invokeMethod<void>('play');
  }

  Future<void> pause() async {
    await initialize();
    await _methods.invokeMethod<void>('pause');
  }

  Future<void> seek(Duration position, {int? index}) async {
    await initialize();
    await _methods.invokeMethod<void>('seek', {
      'positionMs': position.inMilliseconds,
      if (index != null) 'index': index,
    });
  }

  Future<void> seekToNext() async {
    await initialize();
    await _methods.invokeMethod<void>('next');
  }

  Future<void> seekToPrevious() async {
    await initialize();
    await _methods.invokeMethod<void>('previous');
  }

  Future<void> setVolume(double volume) async {
    await initialize();
    await _methods.invokeMethod<void>('setVolume', {'volume': volume});
  }

  Future<void> setShuffleModeEnabled(bool enabled) async {
    await initialize();
    await _methods.invokeMethod<void>('setShuffle', {'enabled': enabled});
  }

  Future<void> setLoopMode(LoopMode mode) async {
    await initialize();
    await _methods.invokeMethod<void>('setRepeat', {'mode': mode.index});
  }

  Future<void> moveMediaItem(int from, int to) async {
    await initialize();
    await _methods.invokeMethod<void>('moveItem', {'from': from, 'to': to});
  }

  Future<void> removeMediaItem(int index) async {
    await initialize();
    await _methods.invokeMethod<void>('removeItem', {'index': index});
  }

  Future<void> dispose() async {
    await _eventSubscription?.cancel();
    await _playerStates.close();
    await _indices.close();
    await _positions.close();
    await _durations.close();
    await _playbackEvents.close();
  }
}
