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
    // Keep Android's media session synchronized with the actual player.
    audioPlayer.playbackEventStream.listen(
      (event) {
        playbackState.add(_transformEvent(event));
      },
      onError: (Object error) {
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
      final tag = state?.currentSource?.tag;
      if (tag is MediaItem) {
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
  Future<void> play() => audioPlayer.play();

  @override
  Future<void> pause() => audioPlayer.pause();

  @override
  Future<void> skipToNext() async {
    if (onSkipNext != null) {
      await onSkipNext!();
    } else if (audioPlayer.hasNext) {
      await audioPlayer.seekToNext();
    }
  }

  @override
  Future<void> skipToPrevious() async {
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
