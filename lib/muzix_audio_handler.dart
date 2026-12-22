import 'dart:async';
import 'dart:developer' as developer;
import 'muzix_diagnostics.dart';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';

class MuzixAudioHandler extends BaseAudioHandler with SeekHandler {
  final AudioPlayer audioPlayer;
  Future<void> Function()? onSkipNext;
  Future<void> Function()? onSkipPrevious;

  MuzixAudioHandler({
    required this.audioPlayer,
    this.onSkipNext,
    this.onSkipPrevious,
  }) {
    _diag('Audio handler constructed; player identity=${identityHashCode(audioPlayer)}');
    // Keep Android's media session synchronized with the actual player.
    audioPlayer.playbackEventStream.listen(
      (event) {
        final state = _transformEvent(event);
        _diag('Playback event: playing=${state.playing}, processing=${state.processingState}, controlCount=${state.controls.length}, queueIndex=${event.currentIndex}');
        playbackState.add(state);
      },
      onError: (Object error, StackTrace stackTrace) {
        _diag('Playback event stream ERROR: $error', error: error, stackTrace: stackTrace);
        playbackState.add(
          PlaybackState(
            controls: const [MediaControl.play],
            processingState: AudioProcessingState.error,
            playing: false,
          ),
        );
      },
    );

    // Publish metadata from the currently active AudioSource tag.
    audioPlayer.sequenceStateStream.listen((state) {
      _diag('Sequence state changed: hasState=${state != null}, currentIndex=${state?.currentIndex}, sourceTagType=${state?.currentSource?.tag.runtimeType}');
      final tag = state?.currentSource?.tag;
      if (tag is MediaItem) {
        _diag('Publishing media item metadata (title and artist intentionally omitted)');
        mediaItem.add(tag.copyWith(duration: audioPlayer.duration));
      }
    });

    audioPlayer.durationStream.listen((duration) {
      final current = mediaItem.value;
      if (current != null) {
        mediaItem.add(current.copyWith(duration: duration));
      }
    });
  }

  Future<void> playTrack({
    required String id,
    required String title,
    required String artist,
    String? album,
    Uri? artUri,
    String? url,
    String? filePath,
  }) async {
    final item = MediaItem(
      id: id,
      title: title,
      artist: artist,
      album: album ?? 'Muzix',
      artUri: artUri,
    );

    mediaItem.add(item);

    try {
      if (filePath != null && filePath.isNotEmpty) {
        await audioPlayer.setFilePath(filePath);
      } else if (url != null && url.isNotEmpty) {
        await audioPlayer.setUrl(url);
      } else {
        throw ArgumentError('A valid audio URL or file path is required.');
      }

      mediaItem.add(item.copyWith(duration: audioPlayer.duration));
      await audioPlayer.play();
    } catch (_) {
      playbackState.add(
        PlaybackState(
          controls: const [MediaControl.play],
          processingState: AudioProcessingState.error,
          playing: false,
        ),
      );
      rethrow;
    }
  }

  @override
  Future<void> play() {
    _diag('Media-session PLAY command received');
    return audioPlayer.play();
  }

  @override
  Future<void> pause() {
    _diag('Media-session PAUSE command received');
    return audioPlayer.pause();
  }

  @override
  Future<void> skipToNext() async {
    _diag('Media-session SKIP NEXT command received');
    if (onSkipNext != null) {
      await onSkipNext!();
    } else if (audioPlayer.hasNext) {
      await audioPlayer.seekToNext();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    _diag('Media-session SKIP PREVIOUS command received');
    if (onSkipPrevious != null) {
      await onSkipPrevious!();
    } else if (audioPlayer.hasPrevious) {
      await audioPlayer.seekToPrevious();
    } else {
      await audioPlayer.seek(Duration.zero);
    }
  }

  @override
  Future<void> seek(Duration position) => audioPlayer.seek(position);

  @override
  Future<void> stop() async {
    _diag('Media-session STOP command received');
    await audioPlayer.stop();

    playbackState.add(
      playbackState.value.copyWith(
        playing: false,
        processingState: AudioProcessingState.idle,
        controls: const [],
      ),
    );

    await super.stop();
  }

  @override
  Future<void> onTaskRemoved() async {
    final state = playbackState.value;
    _diag(
      'Android task removed: playing=${state.playing}, '
      'processing=${state.processingState}',
    );

    // Do not stop an active music session just because the UI task was
    // dismissed. The audio_service foreground service should keep playing.
    if (state.playing) {
      _diag('Task removed while playing; keeping playback active.');
      return;
    }

    _diag('Task removed while not playing; stopping idle audio service.');
    await stop();
  }

  void _diag(String message, {Object? error, StackTrace? stackTrace}) {
    developer.log(message, name: 'MUZIX_MEDIA_DIAG', error: error, stackTrace: stackTrace);
    unawaited(MuzixDiagnostics.record('HANDLER: $message${error == null ? '' : ' | errorType=${error.runtimeType}'}'));
  }

  PlaybackState _transformEvent(PlaybackEvent event) {
    final playing = audioPlayer.playing;

    return PlaybackState(
      controls: [
        MediaControl.skipToPrevious,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.stop,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: _mapProcessingState(audioPlayer.processingState),
      playing: playing,
      updatePosition: audioPlayer.position,
      bufferedPosition: audioPlayer.bufferedPosition,
      speed: audioPlayer.speed,
      queueIndex: event.currentIndex,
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
}
