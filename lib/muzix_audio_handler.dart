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
    audioPlayer.playbackEventStream.map(_transformEvent).pipe(playbackState);
    audioPlayer.currentIndexStream.listen((index) {
      final items = queue.value;
      if (index != null && index >= 0 && index < items.length) {
        mediaItem.add(items[index].copyWith(duration: audioPlayer.duration));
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
    final initialItem = MediaItem(
      id: id,
      title: title,
      artist: artist,
      album: album ?? 'Muzix',
      artUri: artUri,
    );
    mediaItem.add(initialItem);

    Duration? duration;
    if (filePath != null && filePath.isNotEmpty) {
      duration = await audioPlayer.setFilePath(filePath);
    } else if (url != null && url.isNotEmpty) {
      duration = await audioPlayer.setUrl(url);
    }

    if (duration != null) {
      mediaItem.add(initialItem.copyWith(duration: duration));
    }

    await audioPlayer.play();
  }

  @override
  Future<void> play() => audioPlayer.play();

  @override
  Future<void> pause() => audioPlayer.pause();

  @override
  Future<void> skipToNext() async {
    if (onSkipNext != null) {
      await onSkipNext!();
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (onSkipPrevious != null) {
      await onSkipPrevious!();
    }
  }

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

  @override
  Future<void> seek(Duration position) => audioPlayer.seek(position);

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
