import 'dart:async';
import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';

class MuzixAudioHandler extends BaseAudioHandler
    with QueueHandler, SeekHandler {
  final AudioPlayer player;
  final List<StreamSubscription<dynamic>> _subs = [];

  MuzixAudioHandler({AudioPlayer? audioPlayer})
      : player = audioPlayer ?? AudioPlayer() {
    playbackState.add(
      PlaybackState(
        controls: const [
          MediaControl.skipToPrevious,
          MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: AudioProcessingState.idle,
        playing: false,
      ),
    );
    _bindPlayerStreams();
  }

  void _bindPlayerStreams() {
    _subs.add(
      player.playbackEventStream.listen((PlaybackEvent event) {
        final playing = player.playing;
        playbackState.add(
          playbackState.value.copyWith(
            controls: [
              MediaControl.skipToPrevious,
              if (playing) MediaControl.pause else MediaControl.play,
              MediaControl.skipToNext,
            ],
            systemActions: const {
              MediaAction.seek,
              MediaAction.seekForward,
              MediaAction.seekBackward,
            },
            androidCompactActionIndices: const [0, 1, 2],
            processingState: _mapProcessingState(player.processingState),
            playing: playing,
            updatePosition: player.position,
            bufferedPosition: player.bufferedPosition,
            speed: player.speed,
            queueIndex: event.currentIndex,
          ),
        );
      }),
    );

    _subs.add(
      player.currentIndexStream.listen((index) {
        final items = queue.value;
        if (index == null || index < 0 || index >= items.length) return;
        mediaItem.add(items[index]);
      }),
    );

    _subs.add(
      player.sequenceStateStream.listen((sequenceState) {
        final sequence = sequenceState?.effectiveSequence;
        if (sequence == null || sequence.isEmpty) return;
        final items = <MediaItem>[];
        for (final source in sequence) {
          final tag = source.tag;
          if (tag is MediaItem) {
            items.add(tag);
          }
        }
        if (items.isNotEmpty) {
          queue.add(items);
        }
      }),
    );
  }

  AudioProcessingState _mapProcessingState(ProcessingState state) {
    switch (state) {
      case ProcessingState.idle:
        return AudioProcessingState.idle;
      case ProcessingState.loading:
        return AudioProcessingState.loading;
      case ProcessingState.buffering:
        return AudioProcessingState.buffering;
      case ProcessingState.ready:
        return AudioProcessingState.ready;
      case ProcessingState.completed:
        return AudioProcessingState.completed;
    }
  }

  @override
  Future<void> play() => player.play();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> seek(Duration position) => player.seek(position);

  @override
  Future<void> skipToNext() => player.seekToNext();

  @override
  Future<void> skipToPrevious() => player.seekToPrevious();

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    await player.setShuffleModeEnabled(shuffleMode == AudioServiceShuffleMode.all);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    switch (repeatMode) {
      case AudioServiceRepeatMode.none:
        await player.setLoopMode(LoopMode.off);
      case AudioServiceRepeatMode.one:
        await player.setLoopMode(LoopMode.one);
      case AudioServiceRepeatMode.all:
      case AudioServiceRepeatMode.group:
        await player.setLoopMode(LoopMode.all);
    }
  }

  @override
  Future<void> stop() async {
    await player.stop();
    playbackState.add(
      playbackState.value.copyWith(
        playing: false,
        processingState: AudioProcessingState.idle,
      ),
    );
  }

  Future<void> disposeHandler() async {
    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();
  }
}
