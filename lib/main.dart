import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'lyrics_service.dart';
import 'music_service.dart';
import 'muzix_diagnostics.dart';
import 'native_media_session.dart';
import 'muzix_theme_and_loader.dart';
import 'muzix_about_screen.dart';

late final AudioPlayer _sharedPlayer;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await MuzixDiagnostics.startNewSession();
  await MuzixDiagnostics.record(
    'APP: Flutter binding initialized; source version=2.0.1+8',
  );

  // just_audio remains the only audio engine. Android system controls
  // are owned by the native MediaSession service.
  _sharedPlayer = AudioPlayer(handleInterruptions: true);
  NativeMediaSession.initialize(_sharedPlayer);
  await MuzixDiagnostics.record(
    'PLAYER: shared just_audio player created; native Android media bridge ready',
  );
  runApp(const MuzixApp());
}

class MuzixApp extends StatelessWidget {
  const MuzixApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Muzix',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF121212),
        colorScheme: const ColorScheme.dark(
          primary: MuzixColors.cobaltBlue,
          secondary: MuzixColors.crimsonRed,
          surface: Color(0xFF181818),
        ),
      ),
      home: const MuzixIntroScreen(nextScreen: SpotifyShell()),
    );
  }
}

class SpotifyShell extends StatefulWidget {
  const SpotifyShell({super.key});

  @override
  State<SpotifyShell> createState() => _SpotifyShellState();
}

class _SpotifyShellState extends State<SpotifyShell> {
  final MusicService _musicService = MusicService();
  final LyricsService _lyricsService = LyricsService();
  final AudioPlayer _player = _sharedPlayer;
  final TextEditingController _searchController = TextEditingController();

  int _selectedTab = 0;
  String _selectedChip = 'All';
  String _libraryFilter = 'All';

  // User Customization Settings (From Screen Recording + New Upgrades)
  bool _amoledBlack = true;
  bool _dataSaverImages = false;
  bool _loadLastSessionOnStart = true;
  bool _replayOnSkipPrev = true;
  bool _coverSwipeGestures = true;
  bool _coverVerticalVolume = true;
  bool _miniShowDownload = true;
  bool _miniShowLike = true;
  bool _miniShowNext = true;
  bool _miniDense = false;
  String _streamQuality = '160kbps';
  int _crossfadeSeconds = 3;
  double _currentVolume = 1.0;

  // Home Sections & Session History
  List<Song> _lastSessionSongs = [];
  List<Song> _trendingSongs = [];
  List<Song> _madeForYou = [];
  List<Song> _chillMix = [];
  List<Song> _quickPicks = [];
  bool _homeLoading = true;
  String? _homeError;

  // Search State
  List<Song> _searchResults = [];
  List<String> _searchHistory = [];
  bool _searchLoading = false;
  bool _hasSearched = false;
  String? _searchError;
  int _searchRequestId = 0;
  Timer? _searchDebounce;
  Timer? _sleepTimer;
  final ScrollController _lyricsScrollController = ScrollController();
  final DraggableScrollableController _upNextController = DraggableScrollableController();

  // Library & Wrapped Stats
  List<Song> _savedSongs = [];
  // Custom playlists are stored as JSON in SharedPreferences. Each playlist
  // keeps complete song metadata so it can be played after an app restart.
  List<Map<String, dynamic>> _playlists = [];
  final Set<String> _likedSongIds = {};
  final Set<String> _downloadingIds = {};
  final Map<String, double> _downloadProgress = {};
  int _totalListeningSeconds = 0;
  Map<String, int> _songPlayCounts = {};
  Map<String, String> _songTitlesCache = {};
  Map<String, int> _artistPlayCounts = {};
  Timer? _statsTimer;
  SharedPreferences? _preferences;
  bool _statsWriteInProgress = false;
  bool _sessionWriteInProgress = false;
  bool _notificationPermissionAttempted = false;
  final List<StreamSubscription<dynamic>> _playerSubscriptions = [];
  DateTime _lastPositionUiUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  // Active Queue & Player State
  List<Song> _queue = [];
  int _currentIndex = -1;
  bool _isPlaying = false;
  bool _isBuffering = false;
  bool _isShuffle = false;
  LoopMode _loopMode = LoopMode.off;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isCrossfading = false;
  int _lastRecordedQueueIndex = -1;
  late Future<void> _audioReady;

  Song? get _currentSong =>
      (_currentIndex >= 0 && _currentIndex < _queue.length)
          ? _queue[_currentIndex]
          : null;

  Color get _bgColor =>
      _amoledBlack ? Colors.black : const Color(0xFF121212);

  Color get _cardColor =>
      _amoledBlack ? const Color(0xFF141418) : const Color(0xFF1E1E1E);

  @override
  void initState() {
    super.initState();
    NativeMediaSession.setCommandHandler(_handleNativeMediaCommand);
    unawaited(
      MuzixDiagnostics.record(
        'PLAYER: shared AudioPlayer attached; native Android media session bridge enabled',
      ),
    );
    _playerSubscriptions.add(_player.playerStateStream.listen((state) {
      unawaited(_syncNativeMediaSession());
      unawaited(
        MuzixDiagnostics.record(
          'PLAYER_STATE: playing=${state.playing}, processing=${state.processingState.name}',
        ),
      );
    }));
    _playerSubscriptions.add(_player.sequenceStateStream.listen((state) {
      unawaited(_syncNativeMediaSession());
      final source = state?.currentSource;
      final tag = source?.tag;
      unawaited(
        MuzixDiagnostics.record(
          'MEDIA_ITEM: hasCurrentSource=${source != null}, '
          'tagIsMap=${tag is Map}',
        ),
      );
    }));
    _audioReady = _initAudio();
    unawaited(_loadPreferencesAndData());
    _startListeningTracker();
    _playerSubscriptions.add(_player.playbackEventStream.listen(
      (_) {},
      onError: (Object error) async {
        // Try the next queued track after a playback failure. The audio
        // native media session receives playback state through the player bridge.
        if (!_player.hasNext) return;
        try {
          await _player.seekToNext();
          await _player.play();
        } catch (_) {
          // Keep the failure contained; the handler reports media-session state.
        }
      },
    ));
  }

  void _startListeningTracker() {
    _statsTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (_statsWriteInProgress) return;
      _statsWriteInProgress = true;
      try {
        if (_isPlaying && _currentSong != null) {
          _totalListeningSeconds += 5;
          final prefs = _preferences ?? await SharedPreferences.getInstance();
          _preferences = prefs;
          await prefs.setInt('wrapped_total_sec', _totalListeningSeconds);
        }
        if (_queue.isNotEmpty) await _persistPlaybackSession();
      } catch (error) {
        await MuzixDiagnostics.record(
          'STATS: periodic persistence failed (${error.runtimeType})',
        );
      } finally {
        _statsWriteInProgress = false;
      }
    });
  }

  Future<void> _initAudio() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    await MuzixDiagnostics.record(
      'AUDIO_SESSION: music configuration applied; player interruption handling enabled',
    );
    if (!mounted) return;

    _playerSubscriptions.add(_player.playerStateStream.listen((state) {
      if (!mounted) return;
      setState(() {
        _isPlaying = state.playing &&
            state.processingState != ProcessingState.completed;
        _isBuffering = state.processingState == ProcessingState.loading ||
            state.processingState == ProcessingState.buffering;
      });
      if ((!state.playing ||
              state.processingState == ProcessingState.completed) &&
          _isCrossfading) {
        _isCrossfading = false;
        unawaited(_player.setVolume(_currentVolume));
      }
    }));

    _playerSubscriptions.add(_player.currentIndexStream.listen((idx) {
      if (mounted && idx != null && idx >= 0 && idx < _queue.length) {
        unawaited(_syncNativeMediaSession());
        setState(() => _currentIndex = idx);
        if (idx != _lastRecordedQueueIndex) {
          _lastRecordedQueueIndex = idx;
          _recordTrackPlay(_queue[idx]);
        }
      }
    }));

    _playerSubscriptions.add(_player.positionStream.listen((pos) {
      unawaited(_syncNativeMediaSession());
      if (!mounted) return;
      final now = DateTime.now();
      // The position stream updates several times per second. Limit rebuilds
      // of the full tab tree to four per second; the full-player slider has its
      // own StreamBuilder and remains independently responsive.
      if (now.difference(_lastPositionUiUpdate) >=
              const Duration(milliseconds: 250) ||
          pos == Duration.zero) {
        _lastPositionUiUpdate = now;
        setState(() => _position = pos);
      }
      unawaited(_handleSmoothCrossfade(pos));
    }));

    _playerSubscriptions.add(_player.durationStream.listen((dur) {
      unawaited(_syncNativeMediaSession());
      if (mounted && dur != null && dur != _duration) {
        setState(() => _duration = dur);
      }
    }));
  }

  Future<void> _ensureNotificationPermission() async {
    if (!Platform.isAndroid || _notificationPermissionAttempted) return;
    _notificationPermissionAttempted = true;
    try {
      var status = await Permission.notification.status;
      if (status.isDenied) {
        status = await Permission.notification.request();
      }
      await MuzixDiagnostics.record(
        'NOTIFICATION_PERMISSION: status=${status.name}',
      );
      if (!status.isGranted && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text(
              'Allow Muzix notifications to show playback controls.',
            ),
            action: SnackBarAction(
              label: 'SETTINGS',
              onPressed: () => openAppSettings(),
            ),
          ),
        );
      }
    } catch (error) {
      await MuzixDiagnostics.record(
        'NOTIFICATION_PERMISSION: request failed (${error.runtimeType})',
      );
    }
  }

  Future<void> _playWithNotificationPermission() async {
    await _ensureNotificationPermission();
    await _player.play();
  }

  Map<String, dynamic> _mediaItemForSong(Song song, {Duration? duration}) => {
        'id': song.id,
        'title': song.title,
        'artist': song.artist,
        'album': song.album.isNotEmpty ? song.album : 'Muzix',
        'artUri': song.imageUrl.startsWith('http') ? song.imageUrl : null,
        'durationMs': duration?.inMilliseconds,
      };

  Future<void> _handleNativeMediaCommand(String action, [int? positionMs]) async {
    switch (action) {
      case 'play':
        await _player.play();
        break;
      case 'pause':
        await _player.pause();
        break;
      case 'next':
        if (_player.hasNext) await _player.seekToNext();
        break;
      case 'previous':
        if (_player.hasPrevious) {
          await _player.seekToPrevious();
        } else {
          await _player.seek(Duration.zero);
        }
        break;
      case 'seek':
        if (positionMs != null && positionMs >= 0) {
          await _player.seek(Duration(milliseconds: positionMs));
        }
        break;
    }
  }

  Future<void> _syncNativeMediaSession() async {
    if (!Platform.isAndroid || _queue.isEmpty ||
        _currentIndex < 0 || _currentIndex >= _queue.length) return;
    final song = _queue[_currentIndex];
    final duration = _player.duration ?? Duration.zero;
    await NativeMediaSession.update(
      title: song.title,
      artist: song.artist,
      album: song.album.isNotEmpty ? song.album : 'Muzix',
      durationMs: duration.inMilliseconds,
      positionMs: _player.position.inMilliseconds,
      playing: _player.playing,
      artworkUri: song.imageUrl.startsWith('http') ? song.imageUrl : null,
    );
  }

  Future<void> _handleSmoothCrossfade(Duration pos) async {
    final fadeWindowMs = _crossfadeSeconds * 1000;
    final remainingMs = _duration.inMilliseconds - pos.inMilliseconds;

    // A queue edit, pause, completed track, or disabled fade can invalidate
    // a fade after volume has already been lowered. Restore the user's volume.
    if (_isCrossfading &&
        (!_isPlaying ||
            _crossfadeSeconds <= 0 ||
            !_player.hasNext ||
            _duration.inSeconds <= _crossfadeSeconds + 2 ||
            remainingMs > fadeWindowMs ||
            remainingMs <= 0)) {
      _isCrossfading = false;
      await _player.setVolume(_currentVolume);
      return;
    }

    if (_crossfadeSeconds <= 0 ||
        !_isPlaying ||
        _duration.inSeconds <= _crossfadeSeconds + 2 ||
        !_player.hasNext) {
      return;
    }

    if (remainingMs > 0 && remainingMs <= fadeWindowMs) {
      _isCrossfading = true;
      final ratio = (remainingMs / fadeWindowMs).clamp(0.05, 1.0).toDouble();
      await _player.setVolume(ratio * _currentVolume);
    }
  }

  Future<void> _loadPreferencesAndData() async {
    final prefs = await SharedPreferences.getInstance();
    _preferences = prefs;
    if (!mounted) return;
    setState(() {
      _amoledBlack = prefs.getBool('amoledBlack') ?? true;
      _dataSaverImages = prefs.getBool('dataSaverImages') ?? false;
      _loadLastSessionOnStart = prefs.getBool('loadLastSessionOnStart') ?? true;
      _replayOnSkipPrev = prefs.getBool('replayOnSkipPrev') ?? true;
      _coverSwipeGestures = prefs.getBool('coverSwipeGestures') ?? true;
      _coverVerticalVolume = prefs.getBool('coverVerticalVolume') ?? true;
      _miniShowDownload = prefs.getBool('miniShowDownload') ?? true;
      _miniShowLike = prefs.getBool('miniShowLike') ?? true;
      _miniShowNext = prefs.getBool('miniShowNext') ?? true;
      _miniDense = prefs.getBool('miniDense') ?? false;
      _streamQuality = prefs.getString('streamQuality') ?? '160kbps';
      _crossfadeSeconds = prefs.getInt('crossfadeSeconds') ?? 3;
      _totalListeningSeconds = prefs.getInt('wrapped_total_sec') ?? 0;

      final playCountsStr = prefs.getString('wrapped_song_counts');
      if (playCountsStr != null) {
        _songPlayCounts = Map<String, int>.from(jsonDecode(playCountsStr));
      }
      final titlesStr = prefs.getString('wrapped_song_titles');
      if (titlesStr != null) {
        _songTitlesCache = Map<String, String>.from(jsonDecode(titlesStr));
      }
      final artistStr = prefs.getString('wrapped_artist_counts');
      if (artistStr != null) {
        _artistPlayCounts = Map<String, int>.from(jsonDecode(artistStr));
      }
    });

    final rawPlaylists = prefs.getString('muzix_custom_playlists_v1');
    final loadedPlaylists = <Map<String, dynamic>>[];
    if (rawPlaylists != null && rawPlaylists.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPlaylists);
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is! Map) continue;
            final map = Map<String, dynamic>.from(entry);
            final rawSongs = map['songs'];
            final songs = <Map<String, dynamic>>[];
            if (rawSongs is List) {
              for (final rawSong in rawSongs) {
                if (rawSong is Map) {
                  songs.add(Map<String, dynamic>.from(rawSong));
                }
              }
            }
            final name = map['name']?.toString().trim() ?? '';
            final id = map['id']?.toString() ?? '';
            if (name.isNotEmpty && id.isNotEmpty) {
              loadedPlaylists.add({'id': id, 'name': name, 'songs': songs});
            }
          }
        }
      } catch (_) {
        await prefs.remove('muzix_custom_playlists_v1');
      }
    }

    _searchHistory = prefs.getStringList('muzix_search_history_v1') ?? [];

    final rawSaved = prefs.getStringList('saved_songs_v2') ?? [];
    final storedLikedIds = prefs.getStringList('liked_song_ids_v1');
    final loadedSaved = <Song>[];
    for (final item in rawSaved) {
      try {
        final decoded = jsonDecode(item);
        if (decoded is! Map) continue;
        final song = Song.fromSavedJson(Map<String, dynamic>.from(decoded));
        if (song.localPath != null && !await File(song.localPath!).exists()) {
          song.localPath = null;
        }
        loadedSaved.add(song);
      } catch (_) {
        // One damaged saved-song entry must not block app startup.
      }
    }

    final rawSession = prefs.getStringList('last_session_v1') ?? [];
    final loadedSession = <Song>[];
    for (final entry in rawSession) {
      try {
        final decoded = jsonDecode(entry);
        if (decoded is Map) {
          loadedSession.add(
            Song.fromSavedJson(Map<String, dynamic>.from(decoded)),
          );
        }
      } catch (_) {
        // Skip an invalid history item and restore the remaining entries.
      }
    }

    if (storedLikedIds != null) {
      _likedSongIds
        ..clear()
        ..addAll(storedLikedIds);
    } else {
      // One-time migration: older versions stored liked and downloaded songs together.
      _likedSongIds
        ..clear()
        ..addAll(loadedSaved.map((song) => song.id));
      await prefs.setStringList('liked_song_ids_v1', _likedSongIds.toList());
    }

    if (mounted) {
      setState(() {
        _savedSongs = loadedSaved;
        _playlists = loadedPlaylists;
        if (_loadLastSessionOnStart) {
          _lastSessionSongs = loadedSession;
        }
      });
    }

    await _audioReady;
    if (!mounted) return;
    if (_loadLastSessionOnStart) {
      await _restorePlaybackSession(prefs);
    }
    await _loadHomeData();
  }

  Future<void> _sharePlaylist(Map<String, dynamic> playlist) async {
    final exportData = jsonEncode({
      'format': 'muzix-playlist-v1',
      'playlist': {
        'name': playlist['name'],
        'songs': _songsInPlaylist(playlist).map((song) => song.toJson()).toList(),
      },
    });
    await Share.share(
      exportData,
      subject: 'Muzix playlist: ${playlist['name']}',
    );
  }

  Future<void> _importPlaylist() async {
    final controller = TextEditingController();
    final raw = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: _cardColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 42, height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white38,
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const Text('Import playlist',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                const Text(
                  'Paste the playlist link from Spotify, YouTube Music, or other music sources.',
                  style: TextStyle(color: Colors.white70, height: 1.4),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: controller,
                  minLines: 1,
                  maxLines: 3,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'Paste playlist link here',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF121212),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        final data = await Clipboard.getData(Clipboard.kTextPlain);
                        if (data?.text != null) controller.text = data!.text!;
                      },
                      icon: const Icon(Icons.content_paste),
                      label: const Text('Paste'),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: () => Navigator.pop(sheetContext, controller.text),
                      child: const Text('Import'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    controller.dispose();
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    try {
      final decoded = jsonDecode(raw.trim());
      if (decoded is! Map || decoded['format'] != 'muzix-playlist-v1' ||
          decoded['playlist'] is! Map) {
        throw const FormatException(
          'This playlist provider link cannot be imported yet. Muzix share data is supported.',
        );
      }
      final source = Map<String, dynamic>.from(decoded['playlist'] as Map);
      final name = source['name']?.toString().trim() ?? '';
      final rawSongs = source['songs'];
      if (name.isEmpty || rawSongs is! List) {
        throw const FormatException('Playlist is missing its name or songs');
      }
      final songs = <Map<String, dynamic>>[];
      for (final entry in rawSongs) {
        if (entry is Map) {
          final song = Song.fromSavedJson(Map<String, dynamic>.from(entry));
          if (song.id.isNotEmpty) songs.add(song.toJson());
        }
      }
      if (songs.isEmpty) throw const FormatException('No valid songs were found');
      setState(() {
        _playlists.insert(0, {
          'id': DateTime.now().microsecondsSinceEpoch.toString(),
          'name': name,
          'songs': songs,
        });
      });
      await _persistPlaylists();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported "$name" with ${songs.length} songs')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error is FormatException
                ? error.message
                : 'Could not import this playlist. Please try again.'),
          ),
        );
      }
    }
  }

  Future<void> _persistPlaylists() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('muzix_custom_playlists_v1', jsonEncode(_playlists));
  }

  List<Song> _songsInPlaylist(Map<String, dynamic> playlist) {
    final raw = playlist['songs'];
    if (raw is! List) return [];
    final songs = <Song>[];
    for (final entry in raw) {
      if (entry is Map) {
        try {
          songs.add(Song.fromSavedJson(Map<String, dynamic>.from(entry)));
        } catch (_) {}
      }
    }
    return songs;
  }

  Future<void> _createPlaylist({Song? addSong}) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _cardColor,
        title: const Text('Create playlist'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(hintText: 'Playlist name'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('CANCEL'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('CREATE'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty || !mounted) return;
    final normalizedName = name.trim().replaceAll(RegExp(r'\\s+'), ' ')
        .split(' ')
        .map((word) => word.isEmpty ? word : '${word[0].toUpperCase()}${word.substring(1).toLowerCase()}')
        .join(' ');
    final playlist = <String, dynamic>{
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'name': normalizedName,
      'songs': <Map<String, dynamic>>[],
    };
    if (addSong != null) playlist['songs'] = [addSong.toJson()];
    setState(() => _playlists.insert(0, playlist));
    await _persistPlaylists();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(addSong == null ? 'Playlist created' : 'Playlist created and song added')),
      );
    }
  }

  Future<void> _addSongToPlaylist(Song song) async {
    if (_playlists.isEmpty) {
      await _createPlaylist(addSong: song);
      return;
    }
    final selectedId = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _cardColor,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Add to playlist', style: TextStyle(fontWeight: FontWeight.bold))),
            ..._playlists.map((playlist) => ListTile(
              leading: const Icon(Icons.queue_music, color: MuzixColors.cobaltBlue),
              title: Text(playlist['name'].toString()),
              subtitle: Text('${_songsInPlaylist(playlist).length} songs'),
              onTap: () => Navigator.pop(sheetContext, playlist['id'].toString()),
            )),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Create new playlist'),
              onTap: () => Navigator.pop(sheetContext, '__create__'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || selectedId == null) return;
    if (selectedId == '__create__') {
      await _createPlaylist(addSong: song);
      return;
    }
    final index = _playlists.indexWhere((p) => p['id'].toString() == selectedId);
    if (index < 0) return;
    final songs = _songsInPlaylist(_playlists[index]);
    if (songs.any((existing) => existing.id == song.id)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Song is already in this playlist')));
      return;
    }
    songs.add(song);
    setState(() => _playlists[index]['songs'] = songs.map((e) => e.toJson()).toList());
    await _persistPlaylists();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Added to ${_playlists[index]['name']}')));
  }

  Future<void> _removeSongFromPlaylist(String playlistId, Song song) async {
    final index = _playlists.indexWhere((p) => p['id'].toString() == playlistId);
    if (index < 0) return;
    final songs = _songsInPlaylist(_playlists[index])..removeWhere((s) => s.id == song.id);
    setState(() => _playlists[index]['songs'] = songs.map((e) => e.toJson()).toList());
    await _persistPlaylists();
  }

  Future<void> _deletePlaylist(String playlistId) async {
    final index = _playlists.indexWhere((p) => p['id'].toString() == playlistId);
    if (index < 0) return;
    final name = _playlists[index]['name'].toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: _cardColor,
        title: const Text('Delete playlist?'),
        content: Text('Delete "$name"? The downloaded and liked songs themselves will not be deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('CANCEL')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('DELETE')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _playlists.removeWhere((p) => p['id'].toString() == playlistId));
    await _persistPlaylists();
  }

  void _openPlaylist(Map<String, dynamic> playlist) {
    final playlistId = playlist['id'].toString();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _bgColor,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, refreshSheet) {
          final current = _playlists.firstWhere(
            (p) => p['id'].toString() == playlistId,
            orElse: () => playlist,
          );
          final songs = _songsInPlaylist(current);
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.72,
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(Icons.queue_music, color: MuzixColors.cobaltBlue, size: 30),
                    title: Text(current['name'].toString(), style: const TextStyle(fontWeight: FontWeight.bold)),
                    subtitle: Text('${songs.length} songs'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Share playlist',
                          icon: const Icon(Icons.share_outlined),
                          onPressed: () => _sharePlaylist(current),
                        ),
                        PopupMenuButton<String>(
                      onSelected: (value) {
                        if (value == 'delete') {
                          Navigator.pop(sheetContext);
                          _deletePlaylist(playlistId);
                        }
                      },
                      itemBuilder: (_) => const [PopupMenuItem(value: 'delete', child: Text('Delete playlist'))],
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: songs.isEmpty
                        ? const Center(child: Text('No songs yet. Add songs from Search or Home.'))
                        : ListView.builder(
                            itemCount: songs.length,
                            itemBuilder: (_, index) => ListTile(
                              leading: _albumImage(songs[index].imageUrl, 44),
                              title: Text(songs[index].title, maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text(songs[index].artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                              trailing: IconButton(
                                tooltip: 'Remove from playlist',
                                icon: const Icon(Icons.remove_circle_outline),
                                onPressed: () async {
                                  await _removeSongFromPlaylist(playlistId, songs[index]);
                                  refreshSheet(() {});
                                },
                              ),
                              onTap: () => _playFromList(songs, index),
                            ),
                          ),
                  ),
                  if (songs.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: () => _playFromList(songs, 0),
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('PLAY PLAYLIST'),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _saveSetting(String key, dynamic val) async {
    final prefs = await SharedPreferences.getInstance();
    if (val is bool) await prefs.setBool(key, val);
    if (val is int) await prefs.setInt(key, val);
    if (val is String) await prefs.setString(key, val);
  }

  Future<void> _recordTrackPlay(Song song) async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _lastSessionSongs.removeWhere((s) => s.id == song.id);
      _lastSessionSongs.insert(0, song);
      if (_lastSessionSongs.length > 12) {
        _lastSessionSongs = _lastSessionSongs.take(12).toList();
      }
      _songPlayCounts[song.id] = (_songPlayCounts[song.id] ?? 0) + 1;
      _songTitlesCache[song.id] = '${song.title} • ${song.artist}';
      final primaryArtist = song.artist.split(',').first.trim();
      _artistPlayCounts[primaryArtist] =
          (_artistPlayCounts[primaryArtist] ?? 0) + 1;
    });

    await prefs.setStringList(
      'last_session_v1',
      _lastSessionSongs.map((s) => jsonEncode(s.toJson())).toList(),
    );
    await prefs.setString('wrapped_song_counts', jsonEncode(_songPlayCounts));
    await prefs.setString('wrapped_song_titles', jsonEncode(_songTitlesCache));
    await prefs.setString(
        'wrapped_artist_counts', jsonEncode(_artistPlayCounts));
  }

  Future<void> _persistSavedSongs() async {
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    _preferences = prefs;
    final encoded = _savedSongs.map((s) => jsonEncode(s.toJson())).toList();
    await prefs.setStringList('saved_songs_v2', encoded);
  }

  Future<void> _toggleLike(Song song) async {
    setState(() {
      if (_likedSongIds.contains(song.id)) {
        _likedSongIds.remove(song.id);
        // Keep the song in the library if its offline file still exists.
        if (_getLocalPath(song.id) == null) {
          _savedSongs.removeWhere((saved) => saved.id == song.id);
        }
      } else {
        _likedSongIds.add(song.id);
        if (!_savedSongs.any((saved) => saved.id == song.id)) {
          _savedSongs.insert(0, song);
        }
      }
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('liked_song_ids_v1', _likedSongIds.toList());
    await _persistSavedSongs();
  }

  bool _isLiked(Song song) => _likedSongIds.contains(song.id);

  String? _getLocalPath(String id) {
    final idx = _savedSongs.indexWhere((s) => s.id == id);
    if (idx != -1 && _savedSongs[idx].isDownloaded) {
      return _savedSongs[idx].localPath;
    }
    return null;
  }

  Future<void> _deleteDownloadedSong(Song song) async {
    final path = _getLocalPath(song.id) ?? song.localPath;
    if (path != null && path.isNotEmpty) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
    final artworkPath = song.artworkLocalPath;
    if (artworkPath != null && artworkPath.isNotEmpty) {
      final artworkFile = File(artworkPath);
      if (await artworkFile.exists()) await artworkFile.delete();
    }
    song.artworkLocalPath = null;
    if (!mounted) return;
    final idx = _savedSongs.indexWhere((s) => s.id == song.id);
    setState(() {
      song.localPath = null;
      if (idx != -1) {
        _savedSongs[idx].localPath = null;
        _savedSongs[idx].artworkLocalPath = null;
        if (!_likedSongIds.contains(song.id)) {
          _savedSongs.removeAt(idx);
        }
      }
    });
    await _persistSavedSongs();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Removed offline file for "${song.title}"')),
      );
    }
  }

  Future<void> _downloadSong(Song song) async {
    if (_downloadingIds.contains(song.id) || _getLocalPath(song.id) != null) return;
    setState(() {
      _downloadingIds.add(song.id);
      _downloadProgress[song.id] = -1;
    });

    final client = http.Client();
    String? temporaryPath;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final safeId = song.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final filePath = '${dir.path}/muzix_$safeId.m4a';
      temporaryPath = '$filePath.part';
      final request = http.Request('GET', Uri.parse(song.getStreamForQuality(_streamQuality)));
      final response = await client.send(request).timeout(const Duration(seconds: 45));
      if (response.statusCode != 200) {
        throw HttpException('Download server returned HTTP ${response.statusCode}.');
      }

      final totalBytes = response.contentLength ?? 0;
      var receivedBytes = 0;
      final tempFile = File(temporaryPath);
      if (await tempFile.exists()) await tempFile.delete();
      final sink = tempFile.openWrite();
      try {
        await for (final chunk in response.stream.timeout(const Duration(seconds: 45))) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (mounted && totalBytes > 0) {
            setState(() => _downloadProgress[song.id] =
                (receivedBytes / totalBytes).clamp(0.0, 1.0).toDouble());
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (receivedBytes == 0 || !await tempFile.exists()) {
        throw const FileSystemException('The downloaded audio file is empty.');
      }
      final finalFile = File(filePath);
      if (await finalFile.exists()) await finalFile.delete();
      await tempFile.rename(filePath);

      song.localPath = filePath;
      // Keep queue artwork available when the device is offline.
      if (song.imageUrl.isNotEmpty) {
        try {
          final artworkResponse = await client
              .get(Uri.parse(song.imageUrl))
              .timeout(const Duration(seconds: 12));
          if (artworkResponse.statusCode == 200 &&
              artworkResponse.bodyBytes.isNotEmpty) {
            final artworkFile = File('${dir.path}/muzix_${safeId}_artwork');
            await artworkFile.writeAsBytes(artworkResponse.bodyBytes, flush: true);
            song.artworkLocalPath = artworkFile.path;
          }
        } catch (_) {
          // Audio download remains successful if artwork cannot be fetched.
        }
      }
      final existingIdx = _savedSongs.indexWhere((saved) => saved.id == song.id);
      void updateSavedSong() {
        if (existingIdx >= 0) {
          _savedSongs[existingIdx].localPath = filePath;
          _savedSongs[existingIdx].artworkLocalPath = song.artworkLocalPath;
        } else {
          _savedSongs.insert(0, song);
        }
      }
      if (mounted) {
        setState(updateSavedSong);
      } else {
        updateSavedSong();
      }
      await _persistSavedSongs();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: MuzixColors.cobaltBlue,
            content: Text('Downloaded "${song.title}" for offline listening',
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        );
      }
    } catch (error) {
      if (temporaryPath != null) {
        final partial = File(temporaryPath);
        if (await partial.exists()) await partial.delete();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download failed. Please retry. ($error)')),
        );
      }
    } finally {
      client.close();
      if (mounted) {
        setState(() {
          _downloadingIds.remove(song.id);
          _downloadProgress.remove(song.id);
        });
      }
    }
  }

  Future<bool> _hasInternetConnection() async {
    try {
      final result = await InternetAddress.lookup('saavn.dev').timeout(const Duration(seconds: 4));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } catch (_) { return false; }
  }

  Future<void> _loadHomeData() async {
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    _preferences = prefs;

    List<Song> decodeCached(String key) {
      final raw = prefs.getStringList(key) ?? [];
      final songs = <Song>[];
      for (final item in raw) {
        try {
          final decoded = jsonDecode(item);
          if (decoded is Map) {
            songs.add(Song.fromSavedJson(Map<String, dynamic>.from(decoded)));
          }
        } catch (_) {
          // Ignore one malformed cached item and keep the remaining shelf.
        }
      }
      return songs;
    }

    final cachedTrending = decodeCached('muzix_home_trending_v1');
    final cachedMadeForYou = decodeCached('muzix_home_personal_v1');
    final cachedChill = decodeCached('muzix_home_pop_v1');
    final cachedQuickPicks = decodeCached('muzix_home_quick_picks_v1');
    final hasCache = cachedTrending.isNotEmpty ||
        cachedMadeForYou.isNotEmpty || cachedChill.isNotEmpty ||
        cachedQuickPicks.isNotEmpty;

    if (mounted) {
      setState(() {
        if (hasCache) {
          _trendingSongs = cachedTrending;
          _madeForYou = cachedMadeForYou;
          _chillMix = cachedChill;
          _quickPicks = cachedQuickPicks;
        }
        _homeLoading = !hasCache;
        _homeError = null;
      });
    }

    try {
      if (!await _hasInternetConnection()) {
        if (!mounted) return;
        setState(() { _homeLoading = false; _homeError = "You're offline"; });
        return;
      }
      final likedSongs = _savedSongs
          .where((song) => _likedSongIds.contains(song.id))
          .toList();
      final preferredArtist = _artistPlayCounts.entries.isNotEmpty
          ? _artistPlayCounts.entries
              .reduce((a, b) => a.value >= b.value ? a : b)
              .key
          : (likedSongs.isNotEmpty
              ? likedSongs.first.artist.split(',').first.trim()
              : (_lastSessionSongs.isNotEmpty
                  ? _lastSessionSongs.first.artist.split(',').first.trim()
                  : 'Arijit Singh'));
      final hour = DateTime.now().hour;
      final timeOfDayQuery = hour >= 5 && hour < 11
          ? 'easy morning music'
          : (hour >= 11 && hour < 17
              ? 'feel good pop hits'
              : (hour >= 17 && hour < 22
                  ? 'popular Malayalam songs'
                  : 'late night chill songs'));
      // Quick Picks uses regional-language catalogue queries, not the word
      // "REGIONAL" appended to a generic search. This is discovery, not a
      // provider-certified chart ranking.
      final results = await Future.wait([
        _musicService.searchSongs('Malayalam latest hit songs', limit: 12),
        _musicService.searchSongs('$preferredArtist Songs', limit: 10),
        _musicService.searchSongs('English Pop Hits', limit: 10),
        _musicService.searchSongs(timeOfDayQuery, limit: 8),
      ]);
      if (!mounted) return;
      if (results.every((songs) => songs.isEmpty) && hasCache) {
        setState(() {
          _homeLoading = false;
          _homeError = null;
        });
        return;
      }
      setState(() {
        if (results[0].isNotEmpty) _trendingSongs = results[0];
        if (results[1].isNotEmpty) _madeForYou = results[1];
        if (results[2].isNotEmpty) _chillMix = results[2];
        if (results[3].isNotEmpty) _quickPicks = results[3];
        _homeLoading = false;
        _homeError = (_trendingSongs.isEmpty &&
                _madeForYou.isEmpty && _chillMix.isEmpty &&
                _quickPicks.isEmpty)
            ? 'Music is temporarily unavailable. Check your connection and try again.'
            : null;
      });
      await prefs.setStringList('muzix_home_trending_v1',
          _trendingSongs.map((song) => jsonEncode(song.toJson())).toList());
      await prefs.setStringList('muzix_home_personal_v1',
          _madeForYou.map((song) => jsonEncode(song.toJson())).toList());
      await prefs.setStringList('muzix_home_pop_v1',
          _chillMix.map((song) => jsonEncode(song.toJson())).toList());
      await prefs.setStringList('muzix_home_quick_picks_v1',
          _quickPicks.map((song) => jsonEncode(song.toJson())).toList());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _homeLoading = false;
        _homeError = hasCache ? null : 'Could not load your music. Please try again.';
      });
      await MuzixDiagnostics.record(
        'HOME: feed loading failed (${error.runtimeType})',
      );
    }
  }

  void _clearSearch() {
    _searchController.clear();
    _searchRequestId++;
    if (!mounted) return;
    setState(() {
      _searchResults = [];
      _searchLoading = false;
      _searchError = null;
      _hasSearched = false;
    });
  }

  void _searchFromHome(String query) {
    setState(() => _selectedTab = 1);
    _performSearch(query);
  }

  Future<void> _performSearch(String query) async {
    if (query.trim().isEmpty) return;
    final requestId = ++_searchRequestId;
    final cleanQuery = query.trim();
    if (!await _hasInternetConnection()) {
      if (!mounted || requestId != _searchRequestId) return;
      setState(() { _searchLoading = false; _hasSearched = true; _searchResults = []; _searchError = "You're offline"; });
      return;
    }
    _searchHistory.removeWhere((entry) => entry.toLowerCase() == cleanQuery.toLowerCase());
    _searchHistory.insert(0, cleanQuery);
    if (_searchHistory.length > 12) _searchHistory = _searchHistory.take(12).toList();
    unawaited(SharedPreferences.getInstance().then((prefs) =>
        prefs.setStringList('muzix_search_history_v1', _searchHistory)));
    setState(() {
      _searchLoading = true;
      _hasSearched = true;
      _searchError = null;
    });
    // Keep diagnostics local to this request so overlapping searches or home
    // feed requests cannot overwrite the error state for the current query.
    final searchService = MusicService();
    final results = await searchService.searchSongs(query, limit: 25);
    if (!mounted || requestId != _searchRequestId) return;
    setState(() {
      _searchResults = results;
      _searchError = searchService.lastSearchError;
      _searchLoading = false;
    });
  }

  AudioSource _buildAudioSource(Song song) {
    final savedLocal = _getLocalPath(song.id) ?? song.localPath;
    final tag = _mediaItemForSong(song);

    if (savedLocal != null && File(savedLocal).existsSync()) {
      return AudioSource.file(savedLocal, tag: tag);
    }
    return AudioSource.uri(
      Uri.parse(song.getStreamForQuality(_streamQuality)),
      tag: tag,
    );
  }

  Future<void> _playFromList(List<Song> list, int index) async {
    if (list.isEmpty || index < 0 || index >= list.length) return;
    setState(() {
      _queue = List.from(list);
      _currentIndex = index;
    });

    try {
      await _ensureNotificationPermission();
      _lastRecordedQueueIndex = index;
      await _player.setVolume(_currentVolume);
      await _player.setAudioSource(
        ConcatenatingAudioSource(
          children: _queue.map(_buildAudioSource).toList(),
        ),
        initialIndex: index,
      );
      await _recordTrackPlay(_queue[index]);
      await _player.play();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Playback error: $e')),
        );
      }
    }
  }

  Future<void> _persistPlaybackSession() async {
    if (_queue.isEmpty || _sessionWriteInProgress) return;
    _sessionWriteInProgress = true;
    try {
      final prefs = _preferences ?? await SharedPreferences.getInstance();
      _preferences = prefs;
      await prefs.setStringList(
        'playback_queue_v1',
        _queue.map((song) => jsonEncode(song.toJson())).toList(),
      );
      await prefs.setInt('playback_index_v1', _currentIndex);
      await prefs.setInt('playback_position_ms_v1', _position.inMilliseconds);
    } catch (_) {
      // Session persistence is best-effort and must never interrupt playback.
    } finally {
      _sessionWriteInProgress = false;
    }
  }

  Future<void> _restorePlaybackSession(SharedPreferences prefs) async {
    final rawQueue = prefs.getStringList('playback_queue_v1');
    if (rawQueue == null || rawQueue.isEmpty) return;
    try {
      final restoredQueue = rawQueue
          .map((entry) => Song.fromSavedJson(
              Map<String, dynamic>.from(jsonDecode(entry) as Map)))
          .where((song) => song.id.isNotEmpty)
          .toList();
      if (restoredQueue.isEmpty) return;
      final storedIndex = prefs.getInt('playback_index_v1') ?? 0;
      final restoredIndex = storedIndex.clamp(0, restoredQueue.length - 1).toInt();
      final storedPosition = prefs.getInt('playback_position_ms_v1') ?? 0;
      if (mounted) {
        setState(() {
          _queue = restoredQueue;
          _currentIndex = restoredIndex;
        });
      } else {
        _queue = restoredQueue;
        _currentIndex = restoredIndex;
      }
      _lastRecordedQueueIndex = restoredIndex;
      await _player.setAudioSource(
        ConcatenatingAudioSource(
          children: restoredQueue.map(_buildAudioSource).toList(),
        ),
        initialIndex: restoredIndex,
        initialPosition: Duration(milliseconds: storedPosition < 0 ? 0 : storedPosition),
      );
      await _player.pause();
      if (mounted) {
        setState(() {
          _position = Duration(milliseconds: storedPosition < 0 ? 0 : storedPosition);
          _isPlaying = false;
        });
      }
    } catch (error) {
      // Keep the saved queue and position: a temporary network/source failure
      // must not erase the user's last playback session.
      _queue = [];
      _currentIndex = -1;
      await MuzixDiagnostics.record(
        'SESSION: restore deferred; saved queue preserved (${error.runtimeType})',
      );
    }
  }

  String _greetingText() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  void dispose() {
    _statsTimer?.cancel();
    _searchDebounce?.cancel();
    _sleepTimer?.cancel();
    _lyricsScrollController.dispose();
    _upNextController.dispose();
    unawaited(_persistPlaybackSession());
    for (final subscription in _playerSubscriptions) {
      unawaited(subscription.cancel());
    }
    _playerSubscriptions.clear();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bgColor,
      body: Stack(
        children: [
          IndexedStack(
            index: _selectedTab,
            children: [
              _buildHomeTab(),
              _buildSearchTab(),
              _buildLibraryTab(),
            ],
          ),
          if (_currentSong != null && MediaQuery.viewInsetsOf(context).bottom == 0)
            Positioned(
              left: 8,
              right: 8,
              bottom: MediaQuery.of(context).viewPadding.bottom + 12,
              child: _buildFloatingMiniPlayer(),
            ),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        backgroundColor: _bgColor,
        selectedItemColor: MuzixColors.cobaltBlue,
        unselectedItemColor: Colors.white54,
        currentIndex: _selectedTab,
        type: BottomNavigationBarType.fixed,
        selectedFontSize: 11,
        unselectedFontSize: 11,
        onTap: (i) => setState(() => _selectedTab = i),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.music_note_outlined),
            activeIcon: Icon(Icons.music_note),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.search),
            label: 'Search',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.library_music_outlined),
            activeIcon: Icon(Icons.library_music),
            label: 'Your Library',
          ),
        ],
      ),
    );
  }

  void _openSettingsPage() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          backgroundColor: _bgColor,
          body: _buildSettingsTab(),
        ),
      ),
    );
  }

  // ==================== TAB 1: SPOTIFY HOME + LAST SESSION ====================
  Widget _buildHomeTab() {
    final chips = ['All', 'Music', 'Trending', 'Pop'];
    // Keep year-stamped search noise out of the compact Home quick grid.
    final cleanTrendingSongs = _trendingSongs
        .where((song) => !RegExp(r'\b20\d{2}\b').hasMatch(song.title))
        .toList();
    final likedAndRecent = <Song>[
      ..._savedSongs.where((song) => _likedSongIds.contains(song.id)),
      ..._lastSessionSongs,
    ];
    final seenLikedRecent = <String>{};
    final likedRecentUnique =
        likedAndRecent.where((song) => seenLikedRecent.add(song.id)).toList();
    return SafeArea(
      child: RefreshIndicator(
        color: MuzixColors.crimsonRed,
        onRefresh: _loadHomeData,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 98),
          children: [
            Row(
              children: [
                SizedBox(
                  width: 34,
                  height: 34,
                  child: CustomPaint(
                    painter: WatercolorClefPainter(progress: 1, glow: 0, compact: true),
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Muzix ♪',
                      style: TextStyle(
                          fontSize: 12,
                          color: Colors.white60,
                          fontWeight: FontWeight.w600),
                    ),
                    Text(
                      _greetingText(),
                      style: const TextStyle(
                          fontSize: 19, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Settings',
                  icon: const Icon(Icons.settings_outlined, color: Colors.white70),
                  onPressed: _openSettingsPage,
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: chips.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final chip = chips[index];
                  final active = _selectedChip == chip;
                  return GestureDetector(
                    onTap: () => setState(() => _selectedChip = chip),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 8),
                      decoration: BoxDecoration(
                        gradient: active ? MuzixColors.pillGradient : null,
                        color: active ? null : _cardColor,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: active
                              ? Colors.transparent
                              : MuzixColors.crimsonRed.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        chip,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 18),
            if (_homeLoading)
              const Padding(
                padding: EdgeInsets.only(top: 90),
                child: Center(
                  child: MuzixLoader(size: 72, label: 'Tuning your mix...'),
                ),
              )
            else if (_homeError != null)
              Padding(
                padding: const EdgeInsets.only(top: 90, left: 24, right: 24),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cloud_off, color: Colors.white54, size: 34),
                      const SizedBox(height: 12),
                      Text(
                        _homeError!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white70),
                      ),
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: _loadHomeData,
                        icon: const Icon(Icons.refresh),
                        label: const Text('RETRY'),
                      ),
                      const SizedBox(height: 8),
                      TextButton.icon(
                        onPressed: _openDownloadsScreen,
                        icon: const Icon(Icons.download_for_offline_outlined),
                        label: const Text('GO TO DOWNLOADS'),
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              if (cleanTrendingSongs.isNotEmpty) ...[
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: cleanTrendingSongs.take(6).length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 3.1,
                  ),
                  itemBuilder: (context, index) {
                    final song = cleanTrendingSongs[index];
                    final isCurrent = _currentSong?.id == song.id;
                    return InkWell(
                      onTap: () => _playFromList(cleanTrendingSongs, index),
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        decoration: BoxDecoration(
                          color: _cardColor,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: isCurrent
                                ? MuzixColors.crimsonRed
                                : Colors.white10,
                            width: isCurrent ? 1.4 : 0.6,
                          ),
                        ),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: const BorderRadius.horizontal(
                                  left: Radius.circular(6)),
                              child: _albumImage(song.imageUrl, 54),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                song.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: isCurrent
                                      ? MuzixColors.warmAmber
                                      : Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 22),
              ],
              if (_quickPicks.isNotEmpty)
                _buildHorizontalShelf('Quick Picks', _quickPicks),
              if (_lastSessionSongs.isNotEmpty)
                _buildHorizontalShelf('Last Session', _lastSessionSongs),
              if (likedRecentUnique.isNotEmpty)
                _buildHorizontalShelf('Based on Liked & Recent Sessions', likedRecentUnique),
              if (_selectedChip == 'All' || _selectedChip == 'Trending')
                _buildHorizontalShelf('Trending (Regional)', _trendingSongs),
              if (_selectedChip == 'All' || _selectedChip == 'Music')
                _buildHorizontalShelf('Made For You', _madeForYou),
              if (_selectedChip == 'All' || _selectedChip == 'Pop')
                _buildHorizontalShelf('Global Charts', _chillMix),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHorizontalShelf(String title, List<Song> songs) {
    if (songs.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 195,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: songs.length,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (context, index) {
              final song = songs[index];
              final isCurrent = _currentSong?.id == song.id;
              return GestureDetector(
                onTap: () => _playFromList(songs, index),
                child: SizedBox(
                  width: 140,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: _albumImage(song.imageUrl, 140),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        song.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                          color: isCurrent
                              ? MuzixColors.warmAmber
                              : Colors.white,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        song.artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: Colors.white60, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 20),
      ],
    );
  }

  // ==================== TAB 2: SMART MUSIC SEARCH ====================
  Widget _buildSearchTab() {
    final genres = [
      {'title': 'Bollywood', 'query': 'Bollywood Hits 2026', 'color': 0xFFE50914},
      {'title': 'Pop', 'query': 'Top Global Pop Songs', 'color': 0xFF2979FF},
      {'title': 'Indie', 'query': 'Indian Indie Songs', 'color': 0xFFFF9100},
      {'title': 'Hip-Hop', 'query': 'Desi Hip Hop Songs', 'color': 0xFF8E24AA},
      {'title': 'Romance', 'query': 'Romantic Hindi Songs', 'color': 0xFFC2185B},
      {'title': 'Workout', 'query': 'Workout Energy Songs', 'color': 0xFF1565C0},
      {'title': '90s Hits', 'query': '90s Bollywood Hits', 'color': 0xFFD84315},
      {'title': 'Party', 'query': 'Dance Party Songs', 'color': 0xFF283593},
    ];

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Text(
              'Search Music',
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchController,
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w600),
              textInputAction: TextInputAction.search,
              onChanged: (value) {
                _searchDebounce?.cancel();
                setState(() {
                  _hasSearched = false;
                  _searchResults = [];
                  _searchError = null;
                });
                final query = value.trim();
                if (query.length >= 2) {
                  _searchDebounce = Timer(const Duration(milliseconds: 450), () {
                    if (mounted && _searchController.text.trim() == query) {
                      _performSearch(query);
                    }
                  });
                }
              },
              onSubmitted: _performSearch,
              decoration: InputDecoration(
                hintText: 'Songs, artists, or albums',
                hintStyle: const TextStyle(color: Colors.white54),
                filled: true,
                fillColor: const Color(0xFF242424),
                prefixIcon: const Icon(Icons.search, color: Colors.white70),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, color: Colors.white70),
                        onPressed: _clearSearch,
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: _searchLoading
                ? const Center(
                    child: MuzixLoader(size: 68, label: 'Finding original tracks...'),
                  )
                : !_hasSearched
                    ? _buildSearchSuggestions()
                    : _searchResults.isNotEmpty
                    ? ListView.builder(
                        padding: const EdgeInsets.only(bottom: 98),
                        itemCount: _searchResults.length,
                        itemBuilder: (context, index) =>
                            _buildSongTile(_searchResults, index),
                      )
                    : _hasSearched
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(_searchError == null ? Icons.search_off : Icons.cloud_off,
                                      color: Colors.white54, size: 42),
                                  const SizedBox(height: 12),
                                  Text(_searchError ?? 'No songs found. Try another search.',
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(color: Colors.white70)),
                                  if (_searchError == "You're offline") ...[
                                    const SizedBox(height: 12),
                                    OutlinedButton.icon(onPressed: () => _performSearch(_searchController.text), icon: const Icon(Icons.refresh), label: const Text('Retry')),
                                    TextButton.icon(onPressed: _openDownloadsScreen, icon: const Icon(Icons.download_for_offline_outlined), label: const Text('Go to Downloads')),
                                  ],
                                  if (_searchError != null && _searchError != "You're offline") ...[
                                    const SizedBox(height: 12),
                                    ElevatedButton.icon(
                                      onPressed: () => _performSearch(_searchController.text),
                                      icon: const Icon(Icons.refresh),
                                      label: const Text('Retry'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 98),
                        itemCount: genres.length,
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 1.75,
                        ),
                        itemBuilder: (context, index) {
                          final g = genres[index];
                          return InkWell(
                            onTap: () {
                              _searchController.text = g['title'] as String;
                              _performSearch(g['query'] as String);
                            },
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Color(g['color'] as int).withValues(alpha: 0.78),
                                    Color.lerp(Color(g['color'] as int), const Color(0xFF121212), 0.42)!,
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Stack(
                                children: [
                                  Align(
                                    alignment: Alignment.bottomRight,
                                    child: Transform.rotate(
                                      angle: -0.22,
                                      child: Icon(
                                        Icons.graphic_eq_rounded,
                                        size: 58,
                                        color: Colors.white.withValues(alpha: 0.20),
                                      ),
                                    ),
                                  ),
                                  Align(
                                    alignment: Alignment.topLeft,
                                    child: Text(
                                      g['title'] as String,
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchSuggestions() {
    final query = _searchController.text.trim().toLowerCase();
    final history = _searchHistory
        .where((entry) => entry.toLowerCase().contains(query))
        .take(6)
        .toList();
    final recentTracks = _lastSessionSongs
        .where((song) =>
            song.title.toLowerCase().contains(query) ||
            song.artist.toLowerCase().contains(query))
        .take(5)
        .toList();
    final hasSuggestions = history.isNotEmpty || recentTracks.isNotEmpty;
    if (!hasSuggestions) {
      return const Center(
        child: Text('Search for a song or artist.',
            style: TextStyle(color: Colors.white54)),
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 98),
      children: [
        if (_searchHistory.isNotEmpty && query.isEmpty)
          Align(alignment: Alignment.centerRight, child: TextButton(
            onPressed: () async { setState(() => _searchHistory.clear()); final prefs = await SharedPreferences.getInstance(); await prefs.remove('muzix_search_history_v1'); },
            child: const Text('Clear history'),
          )),
        if (history.isNotEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Text('RECENT SEARCHES',
                style: TextStyle(color: Colors.white54, fontSize: 11,
                    fontWeight: FontWeight.bold, letterSpacing: 1)),
          ),
        ...history.map((entry) => ListTile(
              dense: true,
              leading: const Icon(Icons.history, color: Colors.white54),
              title: Text(entry, maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              onTap: () {
                _searchController.text = entry;
                _performSearch(entry);
              },
            )),
        if (recentTracks.isNotEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text('FROM YOUR RECENT MUSIC',
                style: TextStyle(color: Colors.white54, fontSize: 11,
                    fontWeight: FontWeight.bold, letterSpacing: 1)),
          ),
        ...recentTracks.map((song) => ListTile(
              dense: true,
              leading: _songArtwork(song, 40),
              title: Text(song.title, maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              subtitle: Text(song.artist, maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              onTap: () => _playFromList(_lastSessionSongs,
                  _lastSessionSongs.indexWhere((item) => item.id == song.id)),
            )),
      ],
    );
  }

  // ==================== TAB 3: LIBRARY + MUZIX WRAPPED CARD ====================
  Widget _buildLibraryTab() {
    final displayedList = _libraryFilter == 'Downloaded'
        ? _savedSongs.where((s) => s.isDownloaded).toList()
        : _savedSongs;

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(
              children: [
                const Text(
                  'Your Library',
                  style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _showMuzixWrappedDialog,
                  icon: const Icon(Icons.auto_graph,
                      color: MuzixColors.warmAmber, size: 20),
                  label: const Text(
                    'Wrapped',
                    style: TextStyle(
                        color: MuzixColors.warmAmber,
                        fontWeight: FontWeight.bold),
                  ),
                ),
                if (displayedList.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.play_circle_fill,
                        color: MuzixColors.cobaltBlue, size: 34),
                    onPressed: () => _playFromList(displayedList, 0),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: ['All', 'Downloaded'].map((filter) {
                final selected = _libraryFilter == filter;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: GestureDetector(
                    onTap: () => setState(() => _libraryFilter = filter),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 7),
                      decoration: BoxDecoration(
                        gradient: selected ? MuzixColors.pillGradient : null,
                        color: selected ? null : _cardColor,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Text(
                        filter,
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            child: Material(
              color: _cardColor,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _openDownloadsScreen,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      const Icon(Icons.download_for_offline_outlined,
                          color: MuzixColors.cobaltBlue, size: 20),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text('Downloads',
                            style: TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      Text(
                        '${_savedSongs.where((song) => song.isDownloaded).length}',
                        style: const TextStyle(color: Colors.white60),
                      ),
                      const SizedBox(width: 6),
                      const Icon(Icons.chevron_right, color: Colors.white54),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                const Expanded(child: Text('Your Playlists', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold))),
                TextButton.icon(
                  onPressed: _importPlaylist,
                  icon: const Icon(Icons.file_download_outlined, size: 18),
                  label: const Text('Import'),
                ),
                TextButton.icon(
                  onPressed: () => _createPlaylist(),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Create'),
                ),
              ],
            ),
          ),
          if (_playlists.isNotEmpty)
            SizedBox(
              height: 94,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                scrollDirection: Axis.horizontal,
                itemCount: _playlists.length,
                separatorBuilder: (_, __) => const SizedBox(width: 10),
                itemBuilder: (_, index) {
                  final playlist = _playlists[index];
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _openPlaylist(playlist),
                    child: Container(
                      width: 178,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: _cardColor, borderRadius: BorderRadius.circular(10)),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 58,
                            height: 58,
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(7),
                              child: Builder(builder: (_) {
                                final tracks = _songsInPlaylist(playlist).take(4).toList();
                                return tracks.isEmpty
                                    ? Container(color: const Color(0xFF292929), child: const Icon(Icons.queue_music, color: Colors.white54))
                                    : GridView.count(
                                        physics: const NeverScrollableScrollPhysics(),
                                        padding: EdgeInsets.zero,
                                        crossAxisCount: 2,
                                        children: List.generate(4, (i) => i < tracks.length
                                            ? _songArtwork(tracks[i], 29)
                                            : Container(color: const Color(0xFF292929), child: const Icon(Icons.music_note, size: 12, color: Colors.white30))),
                                      );
                              }),
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(playlist['name'].toString(), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                                const SizedBox(height: 4),
                                Text('${_songsInPlaylist(playlist).length} songs', style: const TextStyle(color: Colors.white60, fontSize: 11)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Create a playlist to organise your music.', style: TextStyle(color: Colors.white54, fontSize: 12)),
            ),
          Expanded(
            child: displayedList.isEmpty
                ? const Center(
                    child: Text(
                      'Download or heart songs to save them here.',
                      style: TextStyle(color: Colors.white60),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 98),
                    itemCount: displayedList.length,
                    itemBuilder: (context, index) =>
                        _buildSongTile(displayedList, index),
                  ),
          ),
        ],
      ),
    );
  }

  void _showMuzixWrappedDialog() {
    String topSong = 'Play more songs to unlock!';
    if (_songPlayCounts.isNotEmpty) {
      final topId = _songPlayCounts.entries
          .reduce((a, b) => a.value >= b.value ? a : b)
          .key;
      topSong = _songTitlesCache[topId] ?? 'Top Track';
    }

    String topArtist = 'None yet';
    if (_artistPlayCounts.isNotEmpty) {
      topArtist = _artistPlayCounts.entries
          .reduce((a, b) => a.value >= b.value ? a : b)
          .key;
    }

    final mins = (_totalListeningSeconds / 60).ceil();

    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: Colors.transparent,
        contentPadding: EdgeInsets.zero,
        content: Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            gradient: MuzixColors.brandGradient,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'MUZIX WRAPPED',
                style: TextStyle(
                  fontSize: 13,
                  letterSpacing: 2,
                  fontWeight: FontWeight.w900,
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '$mins Minutes Listened',
                style:
                    const TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              const Text('TOP SONG',
                  style: TextStyle(fontSize: 11, color: Colors.white70)),
              Text(topSong,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              const Text('TOP ARTIST',
                  style: TextStyle(fontSize: 11, color: Colors.white70)),
              Text(topArtist,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.bold)),
              const SizedBox(height: 18),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  style: TextButton.styleFrom(backgroundColor: Colors.black38),
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Close',
                      style: TextStyle(color: Colors.white)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ==================== TAB 4: SETTINGS (ALL RECORDING OPTIONS) ====================
  Widget _buildSettingsTab() {
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 98),
        children: [
          const Text('Settings',
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.info_outline, color: MuzixColors.cobaltBlue),
            title: const Text('About Muzix'),
            subtitle: const Text('App version, credits and source information'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const MuzixAboutScreen()),
            ),
          ),
          _sectionHeader('Appearance & Theme'),
          SwitchListTile(
            activeThumbColor: MuzixColors.crimsonRed,
            title: const Text('AMOLED Pitch-Black Background'),
            subtitle: const Text('Pure #000000 dark mode'),
            value: _amoledBlack,
            onChanged: (v) {
              setState(() => _amoledBlack = v);
              _saveSetting('amoledBlack', v);
            },
          ),
          _sectionHeader('Audio & Data Saver'),
          ListTile(
            title: const Text('Streaming & Download Quality'),
            subtitle: Text('Current: $_streamQuality'),
            trailing: DropdownButton<String>(
              value: _streamQuality,
              dropdownColor: const Color(0xFF1E1E24),
              items: ['96kbps', '160kbps', '320kbps']
                  .map((q) => DropdownMenuItem(value: q, child: Text(q)))
                  .toList(),
              onChanged: (v) {
                if (v != null) {
                  setState(() => _streamQuality = v);
                  _saveSetting('streamQuality', v);
                }
              },
            ),
          ),
          ListTile(
            title: Text('Track Fade-out (${_crossfadeSeconds}s)'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Fades the current track before the next one. True overlapping crossfade is not implemented.'),
                Slider(
              activeColor: MuzixColors.cobaltBlue,
              min: 0,
              max: 8,
              divisions: 8,
              value: _crossfadeSeconds.toDouble(),
              onChanged: (v) {
                setState(() => _crossfadeSeconds = v.toInt());
                _saveSetting('crossfadeSeconds', v.toInt());
              },
                ),
              ],
            ),
          ),
          SwitchListTile(
            activeThumbColor: MuzixColors.cobaltBlue,
            title: const Text('Data Saver Mode'),
            subtitle: const Text('Use less mobile data for cover images'),
            value: _dataSaverImages,
            onChanged: (v) {
              setState(() => _dataSaverImages = v);
              _saveSetting('dataSaverImages', v);
            },
          ),
          _sectionHeader('Player & Gestures'),
          SwitchListTile(
            activeThumbColor: MuzixColors.crimsonRed,
            title: const Text('Load Last Session on App Start'),
            value: _loadLastSessionOnStart,
            onChanged: (v) {
              setState(() => _loadLastSessionOnStart = v);
              _saveSetting('loadLastSessionOnStart', v);
            },
          ),
          SwitchListTile(
            activeThumbColor: MuzixColors.crimsonRed,
            title: const Text('Replay Song on Skip Previous'),
            value: _replayOnSkipPrev,
            onChanged: (v) {
              setState(() => _replayOnSkipPrev = v);
              _saveSetting('replayOnSkipPrev', v);
            },
          ),
          SwitchListTile(
            activeThumbColor: MuzixColors.cobaltBlue,
            title: const Text('Swipe Artwork to Skip Tracks'),
            value: _coverSwipeGestures,
            onChanged: (v) {
              setState(() => _coverSwipeGestures = v);
              _saveSetting('coverSwipeGestures', v);
            },
          ),
          SwitchListTile(
            activeThumbColor: MuzixColors.cobaltBlue,
            title: const Text('Vertical Swipe on Cover for Volume'),
            value: _coverVerticalVolume,
            onChanged: (v) {
              setState(() => _coverVerticalVolume = v);
              _saveSetting('coverVerticalVolume', v);
            },
          ),
          _sectionHeader('Mini-Player Customization'),
          SwitchListTile(
            activeThumbColor: MuzixColors.warmAmber,
            title: const Text('Compact Dense Mini-Player'),
            value: _miniDense,
            onChanged: (v) {
              setState(() => _miniDense = v);
              _saveSetting('miniDense', v);
            },
          ),
          _sectionHeader('Playback Diagnostics'),
          ListTile(
            leading: const Icon(Icons.bug_report_outlined, color: MuzixColors.warmAmber),
            title: const Text('Share Muzix Diagnostics'),
            subtitle: const Text('Export playback and media-service events for troubleshooting'),
            onTap: () async {
              try {
                await MuzixDiagnostics.record('USER: Diagnostics export requested');
                final file = await MuzixDiagnostics.exportFile();
                await Share.shareXFiles(
                  [XFile(file.path)],
                  text: 'Muzix playback diagnostics. This file contains technical app events only.',
                );
              } catch (error) {
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Could not export diagnostics: $error')),
                  );
                }
              }
            },
          ),
          _sectionHeader('Backup & Restore'),
          ListTile(
            leading: const Icon(Icons.copy_all, color: MuzixColors.cobaltBlue),
            title: const Text('Copy Library & Settings Backup (JSON)'),
            onTap: () async {
              final data = jsonEncode({
                'savedSongs': _savedSongs.map((s) => s.toJson()).toList(),
                'quality': _streamQuality,
                'crossfade': _crossfadeSeconds,
              });
              await Clipboard.setData(ClipboardData(text: data));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Backup JSON copied to clipboard')),
                );
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 4),
      child: Text(
        title.toUpperCase(),
        style: const TextStyle(
          fontSize: 12,
          letterSpacing: 1.2,
          fontWeight: FontWeight.bold,
          color: MuzixColors.cobaltBlue,
        ),
      ),
    );
  }

  String _playbackContextLabel(Song song, bool downloaded) {
    if (downloaded) return 'PLAYING FROM DOWNLOADS';
    if (_selectedTab == 1) return 'PLAYING FROM SEARCH';
    if (_selectedTab == 2) return 'PLAYING FROM LIBRARY';
    for (final playlist in _playlists) {
      if (_songsInPlaylist(playlist).any((item) => item.id == song.id)) {
        return 'PLAYING FROM ${playlist['name']}'.toUpperCase();
      }
    }
    return 'PLAYING FROM HOME';
  }

  Future<void> _insertQueueSong(Song song, {required bool next}) async {
    if (_queue.any((item) => item.id == song.id)) return;
    final source = _player.audioSource;
    final int insertIndex = next && _currentIndex >= 0 ? (_currentIndex + 1).clamp(0, _queue.length).toInt() : _queue.length;
    if (source is ConcatenatingAudioSource) await source.insert(insertIndex, _buildAudioSource(song));
    if (!mounted) return;
    setState(() => _queue.insert(insertIndex, song));
    await _persistPlaybackSession();
  }

  Future<void> _setSleepTimer() async {
    final minutes = await showModalBottomSheet<int>(
      context: context, backgroundColor: _cardColor,
      builder: (sheetContext) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        const ListTile(title: Text('Sleep timer')),
        for (final value in [15, 30, 45, 60]) ListTile(title: Text('$value minutes'), onTap: () => Navigator.pop(sheetContext, value)),
        ListTile(title: const Text('Cancel sleep timer'), onTap: () => Navigator.pop(sheetContext, 0)),
      ])),
    );
    if (minutes == null) return;
    _sleepTimer?.cancel();
    if (minutes > 0) _sleepTimer = Timer(Duration(minutes: minutes), () { if (mounted) _player.pause(); });
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(minutes == 0 ? 'Sleep timer cancelled' : 'Sleep timer set for $minutes minutes')));
  }

  Future<void> _showTrackActions(Song song) async {
    final downloaded = _getLocalPath(song.id) != null || song.isDownloaded;
    await showModalBottomSheet<void>(
      context: context, backgroundColor: _cardColor,
      builder: (sheetContext) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: _songArtwork(song, 44), title: Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text(song.artist, maxLines: 1, overflow: TextOverflow.ellipsis)),
        ListTile(leading: Icon(downloaded ? Icons.delete_outline : Icons.download_for_offline_outlined), title: Text(downloaded ? 'Remove Download' : 'Download'), onTap: () async { Navigator.pop(sheetContext); if (downloaded) await _deleteDownloadedSong(song); else await _downloadSong(song); }),
        ListTile(leading: const Icon(Icons.play_arrow), title: const Text('Play Next'), onTap: () { Navigator.pop(sheetContext); _insertQueueSong(song, next: true); }),
        ListTile(leading: const Icon(Icons.queue_music), title: const Text('Add to Queue'), onTap: () { Navigator.pop(sheetContext); _insertQueueSong(song, next: false); }),
        ListTile(leading: const Icon(Icons.playlist_add), title: const Text('Add to Playlist'), onTap: () { Navigator.pop(sheetContext); _addSongToPlaylist(song); }),
        ListTile(leading: const Icon(Icons.person_outline), title: const Text('Go to Artist'), onTap: () { Navigator.pop(sheetContext); _searchController.text = song.artist; setState(() => _selectedTab = 1); _performSearch(song.artist); }),
        ListTile(leading: const Icon(Icons.timer_outlined), title: const Text('Sleep Timer'), onTap: () { Navigator.pop(sheetContext); _setSleepTimer(); }),
        const SizedBox(height: 8),
      ])),
    );
  }

  Widget _buildSongTile(List<Song> list, int index) {
    final song = list[index];
    final isSelected = _currentSong?.id == song.id;
    final liked = _isLiked(song);
    final downloaded = _getLocalPath(song.id) != null || song.isDownloaded;
    final downloading = _downloadingIds.contains(song.id);

    return ListTile(
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: _songArtwork(song, 50),
      ),
      title: Text(
        song.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: isSelected ? MuzixColors.warmAmber : Colors.white,
        ),
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: Text(
              song.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
          if (downloading) ...[
            const SizedBox(width: 6),
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                value: (_downloadProgress[song.id] ?? -1) < 0
                    ? null
                    : _downloadProgress[song.id],
                color: MuzixColors.cobaltBlue,
              ),
            ),
          ] else if (downloaded) ...[
            const SizedBox(width: 6),
            const Icon(Icons.download_done_rounded,
                size: 14, color: MuzixColors.cobaltBlue),
          ],
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: Icon(
              liked ? Icons.favorite : Icons.favorite_border,
              color: liked ? MuzixColors.crimsonRed : Colors.white54,
              size: 22,
            ),
            onPressed: () => _toggleLike(song),
          ),
          IconButton(
            tooltip: 'More options',
            icon: const Icon(Icons.more_vert, color: Colors.white60, size: 21),
            onPressed: () => _showTrackActions(song),
          ),
        ],
      ),
      onTap: () => _playFromList(list, index),
    );
  }

  // ==================== CUSTOMIZABLE FLOATING MINI-PLAYER ====================
  Widget _buildFloatingMiniPlayer() {
    final song = _currentSong!;
    final progress = _duration.inMilliseconds > 0
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0).toDouble()
        : 0.0;
    return GestureDetector(
      onTap: _openFullPlayerSheet,
      onHorizontalDragEnd: (details) async {
        final velocity = details.primaryVelocity ?? 0;
        if (velocity < -250 && _player.hasNext) await _player.seekToNext();
        else if (velocity > 250 && _player.hasPrevious) await _player.seekToPrevious();
      },
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF1E1E1E),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: MuzixColors.cobaltBlue.withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                  10, _miniDense ? 4 : 8, 6, _miniDense ? 3 : 6),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: _albumImage(song.imageUrl, _miniDense ? 34 : 42),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          song.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                        Text(
                          song.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  if (_miniShowLike)
                    IconButton(
                      icon: Icon(
                        _isLiked(song)
                            ? Icons.favorite
                            : Icons.favorite_border,
                        color: _isLiked(song)
                            ? MuzixColors.crimsonRed
                            : Colors.white70,
                        size: 21,
                      ),
                      onPressed: () => _toggleLike(song),
                    ),
                  if (_isBuffering)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: MuzixLoader(size: 24),
                    )
                  else
                    IconButton(
                      icon: Icon(
                        _isPlaying ? Icons.pause : Icons.play_arrow,
                        color: MuzixColors.cobaltBlue,
                        size: 28,
                      ),
                      onPressed: () => _isPlaying
                          ? _player.pause()
                          : _playWithNotificationPermission(),
                    ),
                ],
              ),
            ),
            ClipRRect(
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(10)),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 2.5,
                backgroundColor: Colors.white12,
                valueColor: const AlwaysStoppedAnimation<Color>(
                    MuzixColors.crimsonRed),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== FULL-SCREEN PLAYER + VISUALIZER + SYNCED LYRICS ====================
  void _openDownloadsScreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) {
          final downloads = _savedSongs
              .where((song) => _getLocalPath(song.id) != null || song.isDownloaded)
              .toList();
          return Scaffold(
            backgroundColor: _bgColor,
            appBar: AppBar(
              backgroundColor: _bgColor,
              title: const Text('Downloads'),
              actions: [
                if (downloads.isNotEmpty)
                  IconButton(
                    tooltip: 'Play all downloads',
                    icon: const Icon(Icons.play_circle_fill),
                    onPressed: () => _playFromList(downloads, 0),
                  ),
              ],
            ),
            body: downloads.isEmpty
                ? const Center(
                    child: Text('Your downloaded songs will appear here.',
                        style: TextStyle(color: Colors.white60)),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: downloads.length,
                    itemBuilder: (_, index) => _buildSongTile(downloads, index),
                  ),
          );
        },
      ),
    );
  }

  Widget _buildUpNextPanel() {
    return DraggableScrollableSheet(
      controller: _upNextController,
      initialChildSize: 0.16,
      minChildSize: 0.16,
      maxChildSize: 1.0,
      snap: true,
      snapSizes: const [0.16, 1.0],
      builder: (sheetContext, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: _cardColor,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(24),
            ),
            border: Border.all(color: Colors.white10),
          ),
          child: Column(
            children: [
              const SizedBox(height: 10),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () { final target = _upNextController.size < 0.4 ? 1.0 : 0.16; _upNextController.animateTo(target, duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic); },
                child: Container(width: 42, height: 4, decoration: BoxDecoration(color: Colors.white38, borderRadius: BorderRadius.circular(8))),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 18, 10),
                child: Row(
                  children: [
                    const Expanded(
                      child: Center(
                        child: Text(
                          'Up Next',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    Text(
                      '${_queue.length} tracks',
                      style: const TextStyle(color: Colors.white60),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: Colors.white12),
              Expanded(
                child: _queue.isEmpty
                    ? const Center(child: Text('Your queue is empty.'))
                    : ReorderableListView.builder(
                        scrollController: scrollController,
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                        itemCount: _queue.length,
                        onReorder: (oldIndex, newIndex) async {
                          if (newIndex > oldIndex) newIndex--;
                          if (oldIndex == newIndex) return;
                          final source = _player.audioSource;
                          if (source is ConcatenatingAudioSource) {
                            await source.move(oldIndex, newIndex);
                          }
                          if (!mounted) return;
                          setState(() {
                            final moved = _queue.removeAt(oldIndex);
                            _queue.insert(newIndex, moved);
                            _currentIndex = _player.currentIndex ?? _currentIndex;
                          });
                          await _persistPlaybackSession();
                        },
                        itemBuilder: (context, index) {
                          final song = _queue[index];
                          final isCurrent = index == _currentIndex;
                          return ListTile(
                            key: ValueKey('up-next-${song.id}-$index'),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(9),
                              child: _songArtwork(song, 50),
                            ),
                            title: Text(
                              song.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: isCurrent
                                    ? FontWeight.bold
                                    : FontWeight.w500,
                                color: isCurrent
                                    ? MuzixColors.cobaltBlue
                                    : Colors.white,
                              ),
                            ),
                            subtitle: Text(
                              song.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white60),
                            ),
                            trailing: SizedBox(
                              width: 76,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  if (isCurrent)
                                    SizedBox(
                                      width: 28,
                                      child: MuzixBeatVisualizer(
                                        isPlaying: _isPlaying,
                                        height: 22,
                                        barCount: 4,
                                      ),
                                    )
                                  else if (_isLiked(song))
                                    const Icon(
                                      Icons.favorite,
                                      color: MuzixColors.crimsonRed,
                                      size: 19,
                                    )
                                  else
                                    const SizedBox(width: 20),
                                  if (!isCurrent)
                                    ReorderableDragStartListener(
                                      index: index,
                                      child: const Padding(
                                        padding: EdgeInsets.only(left: 8),
                                        child: Icon(
                                          Icons.drag_handle,
                                          color: Colors.white38,
                                        ),
                                      ),
                                    )
                                  else
                                    const SizedBox(width: 20),
                                ],
                              ),
                            ),
                            onTap: () async {
                              await _player.seek(Duration.zero, index: index);
                              await _playWithNotificationPermission();
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _openFullPlayerSheet() {
    bool showLyricsView = false;
    LyricsResult? lyricsData;
    bool loadingLyrics = false;
    String? loadedLyricsSongId;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return StreamBuilder<Duration>(
              stream: _player.positionStream,
              builder: (context, snapshot) {
                final song = _currentSong;
                if (song == null) return const SizedBox.shrink();
                final pos = snapshot.data ?? _position;
                final isDownloaded =
                    _getLocalPath(song.id) != null || song.isDownloaded;

                if (showLyricsView &&
                    !loadingLyrics &&
                    loadedLyricsSongId != song.id) {
                  loadingLyrics = true;
                  loadedLyricsSongId = song.id;
                  _lyricsService
                      .fetchLyrics(song.title, song.artist)
                      .then((res) {
                    if (context.mounted) {
                      setModalState(() {
                        lyricsData = res;
                        loadingLyrics = false;
                      });
                    }
                  });
                }

                return Container(
                  height: MediaQuery.of(context).size.height,
                  padding: EdgeInsets.fromLTRB(24, MediaQuery.of(context).viewPadding.top + 8, 24, MediaQuery.of(context).viewPadding.bottom + 12),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xFF1A237E),
                        Color(0xFF3B0D18),
                        Color(0xFF0A0A0E),
                      ],
                    ),
                    borderRadius: BorderRadius.zero,
                  ),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: Padding(
                          padding: EdgeInsets.only(
                            bottom: 92 + MediaQuery.of(context).viewPadding.bottom,
                          ),
                          child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.keyboard_arrow_down,
                                size: 32),
                            onPressed: () => Navigator.pop(context),
                          ),
                          Text(
                            _playbackContextLabel(song, isDownloaded),
                            style: const TextStyle(
                              fontSize: 12,
                              letterSpacing: 1.8,
                              fontWeight: FontWeight.bold,
                              color: Colors.white70,
                            ),
                          ),
                          Row(
                            children: [
                              IconButton(
                                icon: Icon(
                                  Icons.lyrics_outlined,
                                  color: showLyricsView
                                      ? MuzixColors.warmAmber
                                      : Colors.white,
                                ),
                                onPressed: () => setModalState(
                                    () => showLyricsView = !showLyricsView),
                              ),
                              IconButton(
                                tooltip: 'Track actions',
                                icon: const Icon(Icons.more_vert, color: Colors.white),
                                onPressed: () => _showTrackActions(song),
                              ),
                              IconButton(
                                tooltip: isDownloaded ? 'Remove Download' : 'Download',
                                icon: SizedBox(
                                  width: 25,
                                  height: 25,
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      if (_downloadingIds.contains(song.id))
                                        CircularProgressIndicator(
                                          strokeWidth: 2.2,
                                          value: (_downloadProgress[song.id] ?? -1) < 0
                                              ? null
                                              : _downloadProgress[song.id],
                                          color: MuzixColors.cobaltBlue,
                                        ),
                                      Icon(
                                        isDownloaded
                                            ? Icons.check_circle
                                            : Icons.download_for_offline_outlined,
                                        color: isDownloaded
                                            ? MuzixColors.cobaltBlue
                                            : Colors.white,
                                        size: 21,
                                      ),
                                    ],
                                  ),
                                ),
                                onPressed: () async {
                                  if (isDownloaded) {
                                    await _deleteDownloadedSong(song);
                                  } else {
                                    await _downloadSong(song);
                                  }
                                  setModalState(() {});
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),

                      // Center Area: Either Synced Lyrics OR Interactive Beat-Reactive Artwork
                      Expanded(
                        child: showLyricsView
                            ? _buildLyricsPane(
                                loadingLyrics, lyricsData, pos, setModalState)
                            : Center(
                                child: GestureDetector(
                                  onDoubleTap: () async {
                                    await _toggleLike(song);
                                    setModalState(() {});
                                  },
                                  onHorizontalDragEnd: (details) async {
                                    if (!_coverSwipeGestures) return;
                                    final vx = details.primaryVelocity ?? 0;
                                    if (vx < -250 && _player.hasNext) {
                                      await _player.seekToNext();
                                    } else if (vx > 250 &&
                                        _player.hasPrevious) {
                                      await _player.seekToPrevious();
                                    }
                                    setModalState(() {});
                                  },
                                  onVerticalDragUpdate: (details) async {
                                    if (!_coverVerticalVolume) return;
                                    _currentVolume = (_currentVolume -
                                            details.delta.dy * 0.005)
                                        .clamp(0.0, 1.0).toDouble();
                                    await _player.setVolume(_currentVolume);
                                  },
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(4),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(18),
                                          gradient: _isPlaying
                                              ? MuzixColors.brandGradient
                                              : null,
                                          boxShadow: _isPlaying
                                              ? [
                                                  BoxShadow(
                                                    color: MuzixColors
                                                        .crimsonRed
                                                        .withValues(alpha: 0.4),
                                                    blurRadius: 24,
                                                  ),
                                                ]
                                              : [],
                                        ),
                                        child: ClipRRect(
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          child:
                                              _albumImage(song.imageUrl, 260),
                                        ),
                                      ),
                                      const SizedBox(height: 18),
                                      MuzixBeatVisualizer(
                                          isPlaying: _isPlaying),
                                    ],
                                  ),
                                ),
                              ),
                      ),

                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  song.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 21,
                                      fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  song.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 14, color: Colors.white70),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            iconSize: 30,
                            icon: Icon(
                              _isLiked(song)
                                  ? Icons.favorite
                                  : Icons.favorite_border,
                              color: _isLiked(song)
                                  ? MuzixColors.crimsonRed
                                  : Colors.white,
                            ),
                            onPressed: () async {
                              await _toggleLike(song);
                              setModalState(() {});
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6),
                          trackHeight: 3.5,
                        ),
                        child: Slider(
                          activeColor: MuzixColors.crimsonRed,
                          inactiveColor: Colors.white24,
                          min: 0,
                          max: _duration.inMilliseconds > 0
                              ? _duration.inMilliseconds.toDouble()
                              : 1.0,
                          value: pos.inMilliseconds
                              .clamp(
                                  0,
                                  _duration.inMilliseconds > 0
                                      ? _duration.inMilliseconds
                                      : 1)
                              .toDouble(),
                          onChanged: (val) => _player
                              .seek(Duration(milliseconds: val.toInt())),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(_formatDuration(pos),
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.white60)),
                          Text(_formatDuration(_duration),
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.white60)),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            icon: Icon(
                              Icons.shuffle,
                              color: _isShuffle
                                  ? MuzixColors.cobaltBlue
                                  : Colors.white70,
                            ),
                            onPressed: () async {
                              final next = !_isShuffle;
                              await _player.setShuffleModeEnabled(next);
                              setState(() => _isShuffle = next);
                              setModalState(() {});
                            },
                          ),
                          IconButton(
                            iconSize: 38,
                            icon: const Icon(Icons.skip_previous_rounded),
                            onPressed: () async {
                              if (_replayOnSkipPrev && pos.inSeconds > 3) {
                                await _player.seek(Duration.zero);
                              } else if (_player.hasPrevious) {
                                await _player.seekToPrevious();
                              } else {
                                await _player.seek(Duration.zero);
                              }
                              setModalState(() {});
                            },
                          ),
                          GestureDetector(
                            onTap: () async {
                              if (_player.playing) {
                                await _player.pause();
                              } else {
                                await _playWithNotificationPermission();
                              }
                              setModalState(() {});
                            },
                            child: Container(
                              width: 66,
                              height: 66,
                              decoration: const BoxDecoration(
                                gradient: MuzixColors.brandGradient,
                                shape: BoxShape.circle,
                              ),
                              child: (_player.processingState ==
                                          ProcessingState.loading ||
                                      _player.processingState ==
                                          ProcessingState.buffering)
                                  ? const Center(child: MuzixLoader(size: 32))
                                  : Icon(
                                      _player.playing
                                          ? Icons.pause_rounded
                                          : Icons.play_arrow_rounded,
                                      color: Colors.white,
                                      size: 40,
                                    ),
                            ),
                          ),
                          IconButton(
                            iconSize: 38,
                            icon: const Icon(Icons.skip_next_rounded),
                            onPressed: () async {
                              if (_player.hasNext) {
                                await _player.seekToNext();
                              }
                              setModalState(() {});
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              _loopMode == LoopMode.one
                                  ? Icons.repeat_one
                                  : Icons.repeat,
                              color: _loopMode != LoopMode.off
                                  ? MuzixColors.crimsonRed
                                  : Colors.white70,
                            ),
                            onPressed: () async {
                              final nextMode = _loopMode == LoopMode.off
                                  ? LoopMode.all
                                  : (_loopMode == LoopMode.all
                                      ? LoopMode.one
                                      : LoopMode.off);
                              await _player.setLoopMode(nextMode);
                              setState(() => _loopMode = nextMode);
                              setModalState(() {});
                            },
                          ),
                        ],
                      ),
                    ],
                          ),
                        ),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: MediaQuery.of(context).viewPadding.bottom + 12,
                        height: MediaQuery.of(context).size.height * 0.58,
                        child: _buildUpNextPanel(),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildLyricsPane(
    bool loading,
    LyricsResult? data,
    Duration pos,
    void Function(void Function()) setModalState,
  ) {
    if (loading) {
      return const Center(
        child: MuzixLoader(size: 64, label: 'Syncing lyrics...'),
      );
    }
    if (data == null || !data.hasAny) {
      return const Center(
        child: Text(
          'No synced lyrics found for this song.',
          style: TextStyle(color: Colors.white60, fontSize: 15),
        ),
      );
    }
    if (!data.hasSynced) {
      return SingleChildScrollView(
        child: Text(
          data.plainLyrics,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16, height: 1.7, color: Colors.white70),
        ),
      );
    }
    // Do not highlight a lyric before its timestamp (including silence at 00:00).
    int activeIdx = -1;
    for (int i = 0; i < data.syncedLines.length; i++) {
      if (pos >= data.syncedLines[i].timestamp) {
        activeIdx = i;
      } else {
        break;
      }
    }
    final lyricScrollController = _lyricsScrollController;
    if (activeIdx >= 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (lyricScrollController.hasClients) {
          final target = (activeIdx * 62.0).clamp(0.0, lyricScrollController.position.maxScrollExtent);
          lyricScrollController.animateTo(target, duration: const Duration(milliseconds: 260), curve: Curves.easeOut);
        }
      });
    }
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
        stops: [0.0, 0.12, 0.88, 1.0],
      ).createShader(bounds),
      child: ListView.builder(
      controller: lyricScrollController,
      padding: const EdgeInsets.symmetric(vertical: 36),
      itemCount: data.syncedLines.length,
      itemBuilder: (context, index) {
        final line = data.syncedLines[index];
        final isActive = index == activeIdx;
        return GestureDetector(
          onTap: () => _player.seek(line.timestamp),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              line.text,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: isActive ? 20 : 16,
                fontWeight: isActive ? FontWeight.w900 : FontWeight.w500,
                color: isActive ? MuzixColors.warmAmber : Colors.white54,
              ),
            ),
          ),
        );
      },
      ),
    );
  }

  Widget _songArtwork(Song song, double size) {
    final savedSong = _savedSongs.cast<Song?>().firstWhere(
          (saved) => saved?.id == song.id,
          orElse: () => null,
        );
    final localArtwork = song.artworkLocalPath ??
        savedSong?.artworkLocalPath;
    if (localArtwork != null && localArtwork.isNotEmpty) {
      return Image.file(
        File(localArtwork),
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => _albumImage(song.imageUrl, size),
      );
    }
    return _albumImage(song.imageUrl, size);
  }

  Widget _albumImage(String url, double size) {
    if (url.isEmpty) {
      return Container(
        width: size,
        height: size,
        color: const Color(0xFF202028),
        child: Icon(Icons.music_note, color: Colors.white54, size: size * 0.4),
      );
    }
    final displayUrl = _dataSaverImages
        ? url.replaceAll('500x500', '150x150')
        : url;
    return Image.network(
      displayUrl,
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(
        width: size,
        height: size,
        color: const Color(0xFF202028),
        child: Icon(Icons.music_note, color: Colors.white54, size: size * 0.4),
      ),
    );
  }
}
