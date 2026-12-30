import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:palette_generator/palette_generator.dart';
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

class _SpotifyShellState extends State<SpotifyShell>
    with WidgetsBindingObserver {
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
  bool _miniDense = false;
  String _streamQuality = '160kbps';
  int _crossfadeSeconds = 3;
  double _currentVolume = 1.0;

  // Home Sections & Session History
  List<Song> _lastSessionSongs = [];
  final List<Song> _currentSessionSongs = [];
  List<Song> _trendingSongs = [];
  List<Song> _madeForYou = [];
  List<Song> _chillMix = [];
  bool _homeLoading = true;
  String? _homeError;

  // Search State
  List<Song> _searchResults = [];
  bool _searchLoading = false;
  bool _hasSearched = false;
  String? _searchError;
  int _searchRequestId = 0;

  // Library & Wrapped Stats
  List<Song> _savedSongs = [];
  // Custom playlists are stored as JSON in SharedPreferences. Each playlist
  // keeps complete song metadata so it can be played after an app restart.
  List<Map<String, dynamic>> _playlists = [];
  final Set<String> _likedSongIds = {};
  final Set<String> _downloadingIds = {};
  final Map<String, double> _downloadProgress = {};
  final Map<String, Song> _activeDownloadSongs = {};
  final ValueNotifier<int> _downloadRevision = ValueNotifier<int>(0);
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
      _amoledBlack ? const Color(0xFF141418) : const Color(0xFF222228);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
    // Begin Home feed/cache loading immediately; do not wait for playback
    // restoration or the rest of the saved-library migration.
    unawaited(_loadHomeData());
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

    _likedSongIds
      ..clear()
      ..addAll(storedLikedIds ?? const <String>[]);
    if (storedLikedIds == null) {
      // Downloaded/saved tracks must not automatically become liked tracks.
      await prefs.setStringList('liked_song_ids_v1', const <String>[]);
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

    // Start Home loading while the saved playback session is being restored.
    // The feed loader paints its cached result immediately when available.
    unawaited(_loadHomeData());
    await _audioReady;
    if (!mounted) return;
    if (_loadLastSessionOnStart) {
      await _restorePlaybackSession(prefs);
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
    final playlist = <String, dynamic>{
      'id': DateTime.now().microsecondsSinceEpoch.toString(),
      'name': name.trim(),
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
                    trailing: PopupMenuButton<String>(
                      onSelected: (value) {
                        if (value == 'delete') {
                          Navigator.pop(sheetContext);
                          _deletePlaylist(playlistId);
                        }
                      },
                      itemBuilder: (_) => const [PopupMenuItem(value: 'delete', child: Text('Delete playlist'))],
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
      _currentSessionSongs.removeWhere((s) => s.id == song.id);
      _currentSessionSongs.insert(0, song);
      if (_currentSessionSongs.length > 50) {
        _currentSessionSongs.removeLast();
      }
      _songPlayCounts[song.id] = (_songPlayCounts[song.id] ?? 0) + 1;
      _songTitlesCache[song.id] = '${song.title} • ${song.artist}';
      final primaryArtist = song.artist.split(',').first.trim();
      _artistPlayCounts[primaryArtist] =
          (_artistPlayCounts[primaryArtist] ?? 0) + 1;
    });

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
    if (!mounted) return;
    final idx = _savedSongs.indexWhere((s) => s.id == song.id);
    setState(() {
      song.localPath = null;
      if (idx != -1) {
        _savedSongs[idx].localPath = null;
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
      _activeDownloadSongs[song.id] = song;
      _downloadProgress[song.id] = -1;
      _downloadRevision.value++;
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
            setState(() {
              _downloadProgress[song.id] =
                  (receivedBytes / totalBytes).clamp(0.0, 1.0).toDouble();
              _downloadRevision.value++;
            });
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
      final existingIdx = _savedSongs.indexWhere((saved) => saved.id == song.id);
      void updateSavedSong() {
        if (existingIdx >= 0) {
          _savedSongs[existingIdx].localPath = filePath;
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
          _activeDownloadSongs.remove(song.id);
          _downloadRevision.value++;
        });
      }
    }
  }

  Future<bool> _hasInternetConnection() async {
    try {
      final result = await InternetAddress.lookup('example.com')
          .timeout(const Duration(seconds: 4));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadHomeData() async {
    // Show the last successful Home feed immediately instead of making users
    // wait for all three network searches on every cold start.
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    var hasCachedFeed = false;
    final cachedFeed = prefs.getString('home_feed_cache_v1');
    if (cachedFeed != null && cachedFeed.isNotEmpty) {
      try {
        final decoded = jsonDecode(cachedFeed);
        if (decoded is Map) {
          List<Song> readSongs(String key) {
            final raw = decoded[key];
            if (raw is! List) return [];
            return raw
                .whereType<Map>()
                .map((item) => Song.fromSavedJson(
                    Map<String, dynamic>.from(item)))
                .where((song) => song.id.isNotEmpty)
                .toList();
          }

          final cachedTrending = readSongs('trending');
          final cachedMadeForYou = readSongs('madeForYou');
          final cachedChillMix = readSongs('chillMix');
          hasCachedFeed = cachedTrending.isNotEmpty ||
              cachedMadeForYou.isNotEmpty ||
              cachedChillMix.isNotEmpty;
          if (hasCachedFeed && mounted) {
            setState(() {
              _trendingSongs = cachedTrending;
              _madeForYou = cachedMadeForYou;
              _chillMix = cachedChillMix;
              _homeLoading = false;
              _homeError = null;
            });
          }
        }
      } catch (_) {
        // Ignore an invalid cache and fetch a fresh Home feed.
      }
    }

    final isOnline = await _hasInternetConnection();
    if (!isOnline) {
      if (!mounted) return;
      setState(() {
        _homeLoading = false;
        _homeError = "You're offline";
      });
      return;
    }
    if (mounted) {
      setState(() {
        _homeLoading = !hasCachedFeed;
        _homeError = null;
      });
    }
    try {
      final results = await Future.wait([
        _musicService.searchSongs('Top Bollywood Hits 2026', limit: 12),
        _musicService.searchSongs('Arijit Singh Songs', limit: 10),
        _musicService.searchSongs('English Pop Hits', limit: 10),
      ]);
      if (!mounted) return;
      setState(() {
        _trendingSongs = results[0];
        _madeForYou = results[1];
        _chillMix = results[2];
        _homeLoading = false;
        _homeError = results.every((songs) => songs.isEmpty)
            ? (hasCachedFeed
                ? null
                : 'Music is temporarily unavailable. Check your connection and try again.')
            : null;
      });
      if (results.any((songs) => songs.isNotEmpty)) {
        await prefs.setString(
          'home_feed_cache_v1',
          jsonEncode({
            'trending': results[0].map((song) => song.toJson()).toList(),
            'madeForYou': results[1].map((song) => song.toJson()).toList(),
            'chillMix': results[2].map((song) => song.toJson()).toList(),
          }),
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _homeLoading = false;
        _homeError = hasCachedFeed
            ? null
            : 'Could not load your music. Please try again.';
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
    setState(() {
      _searchLoading = true;
      _hasSearched = true;
      _searchError = null;
    });
    if (!await _hasInternetConnection()) {
      if (!mounted || requestId != _searchRequestId) return;
      setState(() {
        _searchLoading = false;
        _searchError = "You're offline";
        _searchResults = [];
      });
      return;
    }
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

  Future<void> _saveCurrentSessionAsLastSession() async {
    if (_currentSessionSongs.isEmpty) return;
    final prefs = _preferences ?? await SharedPreferences.getInstance();
    await prefs.setStringList(
      'last_session_v1',
      _currentSessionSongs.map((song) => jsonEncode(song.toJson())).toList(),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_saveCurrentSessionAsLastSession());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_saveCurrentSessionAsLastSession());
    _statsTimer?.cancel();
    unawaited(_persistPlaybackSession());
    for (final subscription in _playerSubscriptions) {
      unawaited(subscription.cancel());
    }
    _playerSubscriptions.clear();
    _searchController.dispose();
    _downloadRevision.dispose();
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
              _buildSettingsTab(),
            ],
          ),
          if (_currentSong != null)
            Positioned(
              left: 8,
              right: 8,
              bottom: 6,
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
          BottomNavigationBarItem(
            icon: Icon(Icons.tune_outlined),
            activeIcon: Icon(Icons.tune),
            label: 'Settings',
          ),
        ],
      ),
    );
  }

  // ==================== TAB 1: SPOTIFY HOME + LAST SESSION ====================
  Widget _buildHomeTab() {
    final chips = ['All', 'Music', 'Trending', 'Pop'];
    return SafeArea(
      child: RefreshIndicator(
        color: MuzixColors.crimsonRed,
        onRefresh: _loadHomeData,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 98),
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: const BoxDecoration(
                    color: Colors.black,
                    shape: BoxShape.circle,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Image.asset('assets/icon.png', fit: BoxFit.cover),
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
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _searchController,
              style: const TextStyle(color: Colors.white),
              textInputAction: TextInputAction.search,
              onSubmitted: _searchFromHome,
              decoration: InputDecoration(
                hintText: 'Search songs, artists...',
                hintStyle: const TextStyle(color: Colors.white54),
                prefixIcon: const Icon(Icons.search, color: Colors.white70),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close, color: Colors.white70),
                        onPressed: _clearSearch,
                      ),
                filled: true,
                fillColor: _cardColor,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
              ),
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
                      const Text("You're offline",
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white, fontSize: 18,
                          fontWeight: FontWeight.bold)),
                      const SizedBox(height: 14),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 10,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _loadHomeData,
                            icon: const Icon(Icons.refresh),
                            label: const Text('Retry'),
                          ),
                          FilledButton.icon(
                            onPressed: _openDownloadsScreen,
                            icon: const Icon(Icons.download_for_offline),
                            label: const Text('Go to Downloads'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              )
            else ...[
              if (_trendingSongs.isNotEmpty) ...[
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _trendingSongs.take(6).length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 8,
                    crossAxisSpacing: 8,
                    childAspectRatio: 3.1,
                  ),
                  itemBuilder: (context, index) {
                    final song = _trendingSongs[index];
                    final isCurrent = _currentSong?.id == song.id;
                    return InkWell(
                      onTap: () => _playFromList(_trendingSongs, index),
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
              if (_lastSessionSongs.isNotEmpty)
                _buildHorizontalShelf('Last Session', _lastSessionSongs),
              if (_selectedChip == 'All' || _selectedChip == 'Trending')
                _buildHorizontalShelf('Trending Now', _trendingSongs),
              if (_selectedChip == 'All' || _selectedChip == 'Music')
                _buildHorizontalShelf('Made For You', _madeForYou),
              if (_selectedChip == 'All' || _selectedChip == 'Pop')
                _buildHorizontalShelf('Global Pop Hits', _chillMix),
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
                        borderRadius: BorderRadius.circular(8),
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
                  color: Colors.black, fontWeight: FontWeight.w600),
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(() {}),
              onSubmitted: _performSearch,
              decoration: InputDecoration(
                hintText: 'Original songs & artists only...',
                hintStyle: const TextStyle(color: Colors.black54),
                filled: true,
                fillColor: Colors.white,
                prefixIcon: const Icon(Icons.search, color: Colors.black87),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear, color: Colors.black87),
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
                                  Text(
                                     _searchError != null ? "You're offline" : 'No songs found. Try another search.',
                                     textAlign: TextAlign.center,
                                     style: const TextStyle(color: Colors.white70)),
                                   if (_searchError != null) ...[
                                     const SizedBox(height: 12),
                                     Wrap(
                                       alignment: WrapAlignment.center,
                                       spacing: 10,
                                       children: [
                                         OutlinedButton.icon(
                                           onPressed: () => _performSearch(_searchController.text),
                                           icon: const Icon(Icons.refresh),
                                           label: const Text('Retry'),
                                         ),
                                         FilledButton.icon(
                                           onPressed: _openDownloadsScreen,
                                           icon: const Icon(Icons.download_for_offline),
                                           label: const Text('Go to Downloads'),
                                         ),
                                       ],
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
                                color: Color(g['color'] as int),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                g['title'] as String,
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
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

  // ==================== TAB 3: LIBRARY + MUZIX WRAPPED CARD ====================

  Widget _buildLibraryTab() {
    final likedSongs = _savedSongs
        .where((song) => _likedSongIds.contains(song.id))
        .toList();

    Widget shortcut({
      required IconData icon,
      required String title,
      required VoidCallback onTap,
    }) {
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: _cardColor,
          borderRadius: BorderRadius.circular(14),
        ),
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
          leading: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: const Color(0xFF292929),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, color: Colors.white, size: 25),
          ),
          title: Text(title, style: const TextStyle(
            color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600,
          )),
          trailing: const Icon(Icons.chevron_right, color: Colors.white54),
          onTap: onTap,
        ),
      );
    }

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(
              children: [
                const Text('Your Library',
                  style: TextStyle(fontSize: 25, fontWeight: FontWeight.bold)),
                const Spacer(),
                IconButton(
                  tooltip: 'Downloads',
                  icon: const Icon(Icons.download_for_offline_outlined),
                  onPressed: _openDownloadsScreen,
                ),
                TextButton.icon(
                  onPressed: _showMuzixWrappedDialog,
                  icon: const Icon(Icons.auto_graph,
                      color: MuzixColors.warmAmber, size: 20),
                  label: const Text('Wrapped', style: TextStyle(
                    color: MuzixColors.warmAmber, fontWeight: FontWeight.bold,
                  )),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 100),
              children: [
                shortcut(
                  icon: Icons.queue_music_rounded,
                  title: 'Now Playing',
                  onTap: () {
                    if (_currentSong != null) {
                      _openFullPlayerSheet();
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Nothing is playing yet.')),
                      );
                    }
                  },
                ),
                shortcut(
                  icon: Icons.history_rounded,
                  title: 'Last Session',
                  onTap: () {
                    if (_lastSessionSongs.isNotEmpty) {
                      _openSongCollection('Last Session', _lastSessionSongs);
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('No previous session found.')),
                      );
                    }
                  },
                ),
                const SizedBox(height: 12),
                Material(
                  color: _cardColor,
                  borderRadius: BorderRadius.circular(14),
                  child: ListTile(
                    leading: const Icon(Icons.favorite_rounded,
                        color: MuzixColors.crimsonRed, size: 25),
                    title: const Text('Liked Songs',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                    subtitle: Text('${likedSongs.length} songs',
                        style: const TextStyle(color: Colors.white54)),
                    trailing: const Icon(Icons.chevron_right, color: Colors.white54),
                    onTap: () => _openSongCollection('Liked Songs', likedSongs),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    const Icon(Icons.queue_music,
                        color: MuzixColors.cobaltBlue, size: 21),
                    const SizedBox(width: 9),
                    const Expanded(child: Text('Playlists', style: TextStyle(
                      fontSize: 19, fontWeight: FontWeight.bold,
                    ))),
                    TextButton.icon(
                      onPressed: () => _createPlaylist(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Create'),
                    ),
                  ],
                ),
                if (_playlists.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('Create a playlist to organise your music.',
                        style: TextStyle(color: Colors.white60)),
                  )
                else
                  ..._playlists.map((playlist) {
                    final songs = _songsInPlaylist(playlist);
                    return Container(
                      margin: const EdgeInsets.only(bottom: 9),
                      decoration: BoxDecoration(
                        color: _cardColor,
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: ListTile(
                        leading: Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: const Color(0xFF292929),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(Icons.queue_music,
                              color: MuzixColors.cobaltBlue),
                        ),
                        title: Text(playlist['name'].toString(),
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text('${songs.length} songs',
                            style: const TextStyle(color: Colors.white60)),
                        trailing: const Icon(Icons.chevron_right,
                            color: Colors.white54),
                        onTap: () => _openPlaylist(playlist),
                      ),
                    );
                  }),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openSongCollection(String title, List<Song> songs) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardColor,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: MediaQuery.of(sheetContext).size.height * 0.72,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 12, 12),
                child: Row(
                  children: [
                    Expanded(child: Text(title, style: const TextStyle(
                      fontSize: 21, fontWeight: FontWeight.bold,
                    ))),
                    IconButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: songs.isEmpty
                    ? const Center(
                        child: Text('No songs here yet.',
                          style: TextStyle(color: Colors.white60)),
                      )
                    : ListView.builder(
                  itemCount: songs.length,
                  itemBuilder: (_, index) => ListTile(
                    leading: _albumImage(songs[index].imageUrl, 48),
                    title: Text(songs[index].title, maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                    subtitle: Text(songs[index].artist, maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      _playFromList(songs, index);
                    },
                  ),
                ),
              ),
              if (songs.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(14),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(sheetContext);
                        _playFromList(songs, 0);
                      },
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('PLAY ALL'),
                    ),
                  ),
                ),
            ],
          ),
        ),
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

  Widget _buildSongTile(List<Song> list, int index) {
    final song = list[index];
    final isSelected = _currentSong?.id == song.id;
    final liked = _isLiked(song);
    final downloaded = _getLocalPath(song.id) != null || song.isDownloaded;
    final downloading = _downloadingIds.contains(song.id);

    return ListTile(
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: _albumImage(song.imageUrl, 50),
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
          if (downloaded) ...[
            const Icon(Icons.download_done_rounded,
                size: 14, color: MuzixColors.cobaltBlue),
            const SizedBox(width: 4),
          ],
          Expanded(
            child: Text(
              song.artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
          ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (downloading)
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                strokeWidth: 2.5,
                value: (_downloadProgress[song.id] ?? -1) < 0
                    ? null
                    : _downloadProgress[song.id],
                color: MuzixColors.cobaltBlue,
              ),
            )
          else
            IconButton(
              icon: Icon(
                downloaded
                    ? Icons.check_circle
                    : Icons.download_for_offline_outlined,
                color: downloaded ? MuzixColors.cobaltBlue : Colors.white54,
                size: 22,
              ),
              onPressed: () => downloaded
                  ? _deleteDownloadedSong(song)
                  : _downloadSong(song),
            ),
          IconButton(
            icon: Icon(
              liked ? Icons.favorite : Icons.favorite_border,
              color: liked ? MuzixColors.crimsonRed : Colors.white54,
              size: 22,
            ),
            onPressed: () => _toggleLike(song),
          ),
          PopupMenuButton<String>(
            tooltip: 'More options',
            icon: const Icon(Icons.more_vert, color: Colors.white60, size: 21),
            onSelected: (value) {
              if (value == 'playlist') _addSongToPlaylist(song);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'playlist', child: Row(children: [Icon(Icons.playlist_add), SizedBox(width: 10), Text('Add to playlist')])),
            ],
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
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF1C1C22),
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
                  10, _miniDense ? 4 : 8, 2, _miniDense ? 3 : 6),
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
                  IconButton(
                    tooltip: _isLiked(song) ? 'Unlike' : 'Like',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(width: 28, height: 40),
                    icon: Icon(
                      _isLiked(song) ? Icons.favorite : Icons.favorite_border,
                      color: _isLiked(song) ? MuzixColors.crimsonRed : Colors.white70,
                      size: 21,
                    ),
                    onPressed: () => _toggleLike(song),
                  ),
                  IconButton(
                    tooltip: 'Previous track',
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(width: 28, height: 40),
                    icon: const Icon(Icons.skip_previous_rounded,
                        color: Colors.white70, size: 22),
                    onPressed: () async {
                      if (_replayOnSkipPrev && _position.inSeconds > 3) {
                        await _player.seek(Duration.zero);
                      } else if (_player.hasPrevious) {
                        await _player.seekToPrevious();
                      } else {
                        await _player.seek(Duration.zero);
                      }
                    },
                  ),
                  if (_isBuffering)
                    const SizedBox(
                      width: 28,
                      height: 40,
                      child: Center(child: MuzixLoader(size: 24)),
                    )
                  else
                    IconButton(
                      tooltip: _isPlaying ? 'Pause' : 'Play',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(width: 28, height: 40),
                      icon: Icon(
                        _isPlaying ? Icons.pause : Icons.play_arrow,
                        color: MuzixColors.cobaltBlue,
                        size: 28,
                      ),
                      onPressed: () => _isPlaying
                          ? _player.pause()
                          : _playWithNotificationPermission(),
                    ),
                  IconButton(
                      tooltip: 'Next track',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(width: 28, height: 40),
                      icon: const Icon(Icons.skip_next_rounded,
                          color: Colors.white70, size: 22),
                      onPressed: () {
                        if (_player.hasNext) _player.seekToNext();
                      },
                    ),
                  PopupMenuButton<String>(
                    tooltip: 'More options',
                    padding: EdgeInsets.zero,
                    useRootNavigator: true,
                    position: PopupMenuPosition.over,
                    offset: const Offset(0, -10),
                    color: const Color(0xFF24242B),
                    elevation: 14,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
                    ),
                    constraints: const BoxConstraints(minWidth: 190, maxWidth: 220),
                    child: const SizedBox(
                      width: 28,
                      height: 40,
                      child: Center(
                        child: Icon(Icons.more_vert, color: Colors.white70, size: 22),
                      ),
                    ),
                    onSelected: (value) {
                      if (value == 'download') {
                        final alreadyDownloaded =
                            _getLocalPath(song.id) != null || song.isDownloaded;
                        if (alreadyDownloaded) {
                          _showAlreadyDownloadedNotice();
                        } else {
                          _downloadSong(song);
                        }
                      } else if (value == 'playlist') {
                        _addSongToPlaylist(song);
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'download',
                        child: Row(children: [
                          Icon(
                            _getLocalPath(song.id) != null || song.isDownloaded
                                ? Icons.download_for_offline
                                : Icons.download_for_offline_outlined,
                            color: _getLocalPath(song.id) != null || song.isDownloaded
                                ? MuzixColors.cobaltBlue
                                : null,
                          ),
                          const SizedBox(width: 10),
                          Text(
                            _getLocalPath(song.id) != null || song.isDownloaded
                                ? 'Downloaded'
                                : 'Download',
                            style: TextStyle(
                              color: _getLocalPath(song.id) != null || song.isDownloaded
                                  ? MuzixColors.cobaltBlue
                                  : null,
                            ),
                          ),
                        ]),
                      ),
                      const PopupMenuItem(
                        value: 'playlist',
                        child: Row(children: [
                          Icon(Icons.playlist_add),
                          SizedBox(width: 10),
                          Text('Add to Playlist'),
                        ]),
                      ),
                    ],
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
  void _showAlreadyDownloadedNotice() {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Already downloaded'),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 2),
        margin: EdgeInsets.fromLTRB(16, 0, 16, 92),
      ),
    );
  }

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
            body: ValueListenableBuilder<int>(
              valueListenable: _downloadRevision,
              builder: (context, revision, _) {
                final active = _activeDownloadSongs.values.toList();
                final completed = _savedSongs
                    .where((song) =>
                        _getLocalPath(song.id) != null || song.isDownloaded)
                    .toList();
                final visible = <Song>[
                  ...active,
                  ...completed.where((song) =>
                      !_activeDownloadSongs.containsKey(song.id)),
                ];
                if (visible.isEmpty) {
                  return const Center(
                    child: Text('Your downloaded songs will appear here.',
                        style: TextStyle(color: Colors.white60)),
                  );
                }
                return ListView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  itemCount: visible.length,
                  itemBuilder: (_, index) => _buildSongTile(visible, index),
                );
              },
            ),
          );
        },
      ),
    );
  }

  void _showQueueManager() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            return SafeArea(
              child: SizedBox(
                height: MediaQuery.of(sheetContext).size.height * 0.72,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 12, 10),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text('Playing Queue',
                                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                          ),
                          Text('${_queue.length} tracks',
                              style: const TextStyle(color: Colors.white60)),
                          IconButton(
                            tooltip: 'Close queue',
                            onPressed: () => Navigator.pop(sheetContext),
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1, color: Colors.white12),
                    Expanded(
                      child: _queue.isEmpty
                          ? const Center(child: Text('Your queue is empty.'))
                          : ReorderableListView.builder(
                              padding: const EdgeInsets.only(bottom: 20),
                              itemCount: _queue.length,
                              onReorder: (oldIndex, newIndex) async {
                                if (newIndex > oldIndex) newIndex--;
                                if (oldIndex == newIndex) return;
                                final source = _player.audioSource;
                                if (source is ConcatenatingAudioSource) {
                                  await source.move(oldIndex, newIndex);
                                }
                                setState(() {
                                  final moved = _queue.removeAt(oldIndex);
                                  _queue.insert(newIndex, moved);
                                  _currentIndex = _player.currentIndex ?? _currentIndex;
                                });
                                await _persistPlaybackSession();
                                setSheetState(() {});
                              },
                              itemBuilder: (context, index) {
                                final song = _queue[index];
                                final isCurrent = index == _currentIndex;
                                return ListTile(
                                  key: ValueKey('queue-${song.id}-$index'),
                                  leading: Icon(
                                    isCurrent ? Icons.equalizer : Icons.music_note,
                                    color: isCurrent ? MuzixColors.warmAmber : Colors.white54,
                                  ),
                                  title: Text(song.title,
                                      maxLines: 1, overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal,
                                        color: isCurrent ? MuzixColors.warmAmber : Colors.white,
                                      )),
                                  subtitle: Text(song.artist,
                                      maxLines: 1, overflow: TextOverflow.ellipsis),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (!isCurrent)
                                        IconButton(
                                          tooltip: 'Remove from queue',
                                          icon: const Icon(Icons.close, size: 19),
                                          onPressed: () async {
                                            final source = _player.audioSource;
                                            if (source is ConcatenatingAudioSource) {
                                              await source.removeAt(index);
                                            }
                                            setState(() {
                                              _queue.removeAt(index);
                                              _currentIndex = _player.currentIndex ?? _currentIndex;
                                            });
                                            await _persistPlaybackSession();
                                            setSheetState(() {});
                                          },
                                        ),
                                      const Icon(Icons.drag_handle, color: Colors.white38),
                                    ],
                                  ),
                                  onTap: () async {
                                    await _player.seek(Duration.zero, index: index);
                                    await _playWithNotificationPermission();
                                    if (sheetContext.mounted) Navigator.pop(sheetContext);
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _openFullPlayerSheet() {
    bool showLyricsView = false;
    LyricsResult? lyricsData;
    bool loadingLyrics = false;
    String? loadedLyricsSongId;
    Color queueAccent = MuzixColors.cobaltBlue;
    String? accentSongId;
    final queueSheetController = DraggableScrollableController();
    final lyricsScrollController = ScrollController();
    int lastActiveLyricsIndex = -1;
    double playerDragOffset = 0;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      enableDrag: false,
      isDismissible: false,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => StreamBuilder<Duration>(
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
              _lyricsService.fetchLyrics(song.title, song.artist, duration: _duration).then((res) {
                if (context.mounted) {
                  setModalState(() {
                    lyricsData = res;
                    loadingLyrics = false;
                  });
                }
              });
            }

            if (accentSongId != song.id) {
              accentSongId = song.id;
              if (song.imageUrl.startsWith('http')) {
                PaletteGenerator.fromImageProvider(
                  NetworkImage(song.imageUrl),
                  size: const Size(180, 180),
                ).then((palette) {
                  if (context.mounted && accentSongId == song.id) {
                    setModalState(() {
                      queueAccent = palette.vibrantColor?.color ??
                          palette.dominantColor?.color ??
                          palette.mutedColor?.color ??
                          MuzixColors.cobaltBlue;
                    });
                  }
                }).catchError((_) {});
              }
            }

            final topGlow =
                Color.lerp(queueAccent, Colors.black, 0.48) ?? Colors.black;
            final midGlow =
                Color.lerp(queueAccent, Colors.black, 0.72) ?? Colors.black;

            return GestureDetector(
              behavior: HitTestBehavior.translucent,
              onVerticalDragUpdate: (details) {
                if (details.delta.dy > 0) {
                  setModalState(() {
                    playerDragOffset = (playerDragOffset + details.delta.dy)
                        .clamp(0.0, MediaQuery.of(context).size.height * 0.65);
                  });
                }
              },
              onVerticalDragEnd: (details) {
                final threshold = MediaQuery.of(context).size.height * 0.28;
                final velocity = details.primaryVelocity ?? 0;
                if (playerDragOffset >= threshold || velocity > 950) {
                  Navigator.pop(context);
                } else {
                  setModalState(() => playerDragOffset = 0);
                }
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                transform: Matrix4.translationValues(0, playerDragOffset, 0),
                child: SizedBox(
                  height: MediaQuery.of(context).size.height * 0.94,
                  child: Stack(
                fit: StackFit.expand,
                children: [
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [topGlow, midGlow, Colors.black],
                        stops: const [0.0, 0.52, 1.0],
                      ),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(22),
                      ),
                    ),
                    child: SafeArea(
                      top: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 8, 24, 82),
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final artworkSize =
                                (constraints.maxWidth * 0.88)
                                    .clamp(0.0, constraints.maxHeight * 0.47)
                                    .toDouble();

                            return Column(
                              children: [
                                SizedBox(
                                  height: 44,
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      IconButton(
                                        padding: EdgeInsets.zero,
                                        icon: const Icon(
                                          Icons.keyboard_arrow_down,
                                          size: 30,
                                        ),
                                        onPressed: () => Navigator.pop(context),
                                      ),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          IconButton(
                                            tooltip: 'Lyrics',
                                            icon: Icon(
                                              Icons.lyrics_outlined,
                                              color: showLyricsView
                                                  ? queueAccent
                                                  : Colors.white,
                                            ),
                                            onPressed: () =>
                                                setModalState(() {
                                              showLyricsView = !showLyricsView;
                                            }),
                                          ),
                                          PopupMenuButton<String>(
                                            tooltip: 'More options',
                                            useRootNavigator: true,
                                            position: PopupMenuPosition.over,
                                            offset: const Offset(0, -10),
                                            color: const Color(0xFF24242B),
                                            elevation: 14,
                                            shape: RoundedRectangleBorder(
                                              borderRadius: BorderRadius.circular(12),
                                              side: BorderSide(color: Colors.white.withValues(alpha: 0.10)),
                                            ),
                                            constraints: const BoxConstraints(minWidth: 190, maxWidth: 220),
                                            icon: const Icon(Icons.more_vert, color: Colors.white),
                                            onSelected: (value) async {
                                              if (value == 'download') {
                                                if (isDownloaded) {
                                                  _showAlreadyDownloadedNotice();
                                                } else {
                                                  final task = _downloadSong(song);
                                                  setModalState(() {});
                                                  await task;
                                                  if (context.mounted) setModalState(() {});
                                                }
                                              } else if (value == 'playlist') {
                                                await _addSongToPlaylist(song);
                                                if (context.mounted) setModalState(() {});
                                              }
                                            },
                                            itemBuilder: (_) => [
                                              PopupMenuItem(
                                                value: 'download',
                                                child: Row(children: [
                                                  Icon(
                                                    isDownloaded
                                                        ? Icons.download_for_offline
                                                        : Icons.download_for_offline_outlined,
                                                    color: isDownloaded
                                                        ? MuzixColors.cobaltBlue
                                                        : null,
                                                  ),
                                                  const SizedBox(width: 10),
                                                  Text(
                                                    isDownloaded ? 'Downloaded' : 'Download',
                                                    style: TextStyle(
                                                      color: isDownloaded
                                                          ? MuzixColors.cobaltBlue
                                                          : null,
                                                    ),
                                                  ),
                                                ]),
                                              ),
                                              const PopupMenuItem(
                                                value: 'playlist',
                                                child: Row(children: [
                                                  Icon(Icons.playlist_add),
                                                  SizedBox(width: 10),
                                                  Text('Add to Playlist'),
                                                ]),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                Expanded(
                                  child: AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 420),
                                    reverseDuration: const Duration(milliseconds: 320),
                                    switchInCurve: Curves.easeOutCubic,
                                    switchOutCurve: Curves.easeInCubic,
                                    transitionBuilder: (child, animation) =>
                                        FadeTransition(
                                      opacity: animation,
                                      child: SlideTransition(
                                        position: Tween<Offset>(
                                          begin: const Offset(0, 0.035),
                                          end: Offset.zero,
                                        ).animate(animation),
                                        child: child,
                                      ),
                                    ),
                                    child: showLyricsView
                                        ? Column(
                                            key: const ValueKey('full-lyrics-view'),
                                            children: [
                                              Padding(
                                                padding: const EdgeInsets.fromLTRB(2, 4, 2, 14),
                                                child: Row(
                                                  children: [
                                                    ClipRRect(
                                                      borderRadius: BorderRadius.circular(7),
                                                      child: _albumImage(song.imageUrl, 44),
                                                    ),
                                                    const SizedBox(width: 12),
                                                    Expanded(
                                                      child: Column(
                                                        crossAxisAlignment: CrossAxisAlignment.start,
                                                        children: [
                                                          Text(
                                                            song.title,
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: const TextStyle(
                                                              color: Colors.white,
                                                              fontSize: 15,
                                                              fontWeight: FontWeight.w800,
                                                            ),
                                                          ),
                                                          const SizedBox(height: 2),
                                                          Text(
                                                            song.artist,
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: const TextStyle(
                                                              color: Colors.white70,
                                                              fontSize: 12,
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                    IconButton(
                                                      tooltip: 'Close lyrics',
                                                      visualDensity: VisualDensity.compact,
                                                      icon: const Icon(Icons.close_rounded, color: Colors.white70),
                                                      onPressed: () => setModalState(() {
                                                        showLyricsView = false;
                                                      }),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              Expanded(
                                                child: AnimatedSwitcher(
                                                  duration: const Duration(milliseconds: 240),
                                                  child: SizedBox.expand(
                                                    key: ValueKey(loadingLyrics
                                                        ? 'lyrics-loading'
                                                        : (lyricsData?.hasAny == true
                                                            ? 'lyrics-loaded-${song.id}'
                                                            : 'lyrics-empty')),
                                                    child: _buildLyricsPane(
                                                      loadingLyrics,
                                                      lyricsData,
                                                      pos,
                                                      setModalState,
                                                      lyricsScrollController,
                                                      (index) {
                                                        if (index == lastActiveLyricsIndex) return;
                                                        lastActiveLyricsIndex = index;
                                                        if (index < 0) return;
                                                        WidgetsBinding.instance.addPostFrameCallback((_) {
                                                          if (!lyricsScrollController.hasClients) return;
                                                          final target = (index * 88.0 + 44.0 -
                                                                  lyricsScrollController.position.viewportDimension * 0.50)
                                                              .clamp(0.0, lyricsScrollController.position.maxScrollExtent);
                                                          lyricsScrollController.animateTo(
                                                            target,
                                                            duration: const Duration(milliseconds: 460),
                                                            curve: Curves.easeInOutCubic,
                                                          );
                                                        });
                                                      },
                                                      () {
                                                        loadedLyricsSongId = null;
                                                        setModalState(() => loadingLyrics = false);
                                                      },
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          )
                                        : Column(
                                            key: const ValueKey('artwork-player-view'),
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              SizedBox(
                                                width: artworkSize,
                                                height: artworkSize,
                                                child: GestureDetector(
                                                  onDoubleTap: () async {
                                                    await _toggleLike(song);
                                                    setModalState(() {});
                                                  },
                                                  onHorizontalDragEnd: (details) async {
                                                    if (!_coverSwipeGestures) return;
                                                    final velocity = details.primaryVelocity ?? 0;
                                                    if (velocity < -250 && _player.hasNext) {
                                                      await _player.seekToNext();
                                                    } else if (velocity > 250 && _player.hasPrevious) {
                                                      await _player.seekToPrevious();
                                                    }
                                                    setModalState(() {});
                                                  },
                                                  onVerticalDragUpdate: (details) async {
                                                    if (!_coverVerticalVolume) return;
                                                    _currentVolume = (_currentVolume - details.delta.dy * 0.005)
                                                        .clamp(0.0, 1.0)
                                                        .toDouble();
                                                    await _player.setVolume(_currentVolume);
                                                  },
                                                  child: ClipRRect(
                                                    borderRadius: BorderRadius.circular(24),
                                                    child: _albumImage(song.imageUrl, artworkSize),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(height: 20),
                                              Text(
                                                song.title,
                                                textAlign: TextAlign.center,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 25,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                song.artist,
                                                textAlign: TextAlign.center,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Colors.white70,
                                                  fontSize: 15,
                                                ),
                                              ),
                                            ],
                                          ),
                                  ),
                                ),
                                SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 8,
                                    ),
                                    overlayShape:
                                        const RoundSliderOverlayShape(
                                      overlayRadius: 16,
                                    ),
                                    trackHeight: 3.5,
                                  ),
                                  child: Slider(
                                    activeColor: Colors.white,
                                    inactiveColor: Colors.white38,
                                    min: 0,
                                    max: _duration.inMilliseconds > 0
                                        ? _duration.inMilliseconds.toDouble()
                                        : 1.0,
                                    value: pos.inMilliseconds
                                        .clamp(
                                          0,
                                          _duration.inMilliseconds > 0
                                              ? _duration.inMilliseconds
                                              : 1,
                                        )
                                        .toDouble(),
                                    onChanged: (value) => _player.seek(
                                      Duration(milliseconds: value.toInt()),
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 4),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        _formatDuration(pos),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                        ),
                                      ),
                                      Text(
                                        _formatDuration(_duration),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 26),
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    IconButton(
                                      iconSize: 26,
                                      icon: Icon(
                                        Icons.shuffle,
                                        color: _isShuffle
                                            ? queueAccent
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
                                      iconSize: 34,
                                      icon: const Icon(
                                        Icons.skip_previous_rounded,
                                      ),
                                      onPressed: () async {
                                        if (_replayOnSkipPrev &&
                                            pos.inSeconds > 3) {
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
                                        width: 78,
                                        height: 78,
                                        decoration: const BoxDecoration(
                                          color: Colors.white,
                                          shape: BoxShape.circle,
                                        ),
                                        child: (_player.processingState ==
                                                    ProcessingState.loading ||
                                                _player.processingState ==
                                                    ProcessingState.buffering)
                                            ? const Center(
                                                child: MuzixLoader(size: 30),
                                              )
                                            : Icon(
                                                _player.playing
                                                    ? Icons.pause_rounded
                                                    : Icons.play_arrow_rounded,
                                                color: Colors.black,
                                                size: 43,
                                              ),
                                      ),
                                    ),
                                    IconButton(
                                      iconSize: 34,
                                      icon: const Icon(Icons.skip_next_rounded),
                                      onPressed: () async {
                                        if (_player.hasNext) {
                                          await _player.seekToNext();
                                        }
                                        setModalState(() {});
                                      },
                                    ),
                                    IconButton(
                                      iconSize: 26,
                                      icon: Icon(
                                        _loopMode == LoopMode.one
                                            ? Icons.repeat_one
                                            : Icons.repeat,
                                        color: _loopMode != LoopMode.off
                                            ? queueAccent
                                            : Colors.white70,
                                      ),
                                      onPressed: () async {
                                        final nextMode =
                                            _loopMode == LoopMode.off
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
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: IconButton(
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 44,
                                      minHeight: 44,
                                    ),
                                    iconSize: 28,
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
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  DraggableScrollableSheet(
                    controller: queueSheetController,
                    initialChildSize: 0.085,
                    minChildSize: 0.085,
                    maxChildSize: 0.62,
                    shouldCloseOnMinExtent: false,
                    snap: true,
                    snapSizes: const [0.085, 0.62],
                    builder: (sheetContext, scrollController) => ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(25),
                      ),
                      child: BackdropFilter(
                        filter: ui.ImageFilter.blur(sigmaX: 34, sigmaY: 34),
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.70),
                            border: Border(
                              top: BorderSide(
                                color: queueAccent.withValues(alpha: 0.28),
                                width: 1,
                              ),
                            ),
                          ),
                          child: Column(
                            children: [
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onVerticalDragUpdate: (details) {
                                  final height =
                                      MediaQuery.of(sheetContext).size.height *
                                          0.94;
                                  final next =
                                      (queueSheetController.size -
                                              details.delta.dy / height)
                                          .clamp(0.085, 0.62)
                                          .toDouble();
                                  queueSheetController.jumpTo(next);
                                },
                                onVerticalDragEnd: (_) {
                                  final target =
                                      queueSheetController.size >= 0.35
                                          ? 0.62
                                          : 0.085;
                                  queueSheetController.animateTo(
                                    target,
                                    duration:
                                        const Duration(milliseconds: 240),
                                    curve: Curves.easeOutCubic,
                                  );
                                },
                                onTap: () {
                                  final target =
                                      queueSheetController.size > 0.2
                                          ? 0.085
                                          : 0.62;
                                  queueSheetController.animateTo(
                                    target,
                                    duration:
                                        const Duration(milliseconds: 280),
                                    curve: Curves.easeOutCubic,
                                  );
                                },
                                child: Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(18, 10, 18, 12),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 42,
                                        height: 5,
                                        decoration: BoxDecoration(
                                          color: Colors.white70,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      const Text(
                                        'Up Next',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: 19,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              Expanded(
                                child: _queue.isEmpty
                                    ? const Center(
                                        child: Text(
                                          'Your queue is empty.',
                                          style: TextStyle(
                                            color: Colors.white70,
                                          ),
                                        ),
                                      )
                                    : ReorderableListView.builder(
                                        scrollController: scrollController,
                                        padding: const EdgeInsets.fromLTRB(
                                          14,
                                          0,
                                          14,
                                          28,
                                        ),
                                        itemCount: _queue.length,
                                        onReorder: (oldIndex, newIndex) async {
                                          if (newIndex > oldIndex) newIndex--;
                                          if (oldIndex == newIndex) return;
                                          final source = _player.audioSource;
                                          if (source is ConcatenatingAudioSource) {
                                            await source.move(oldIndex, newIndex);
                                          }
                                          setState(() {
                                            final moved = _queue.removeAt(oldIndex);
                                            _queue.insert(newIndex, moved);
                                            _currentIndex =
                                                _player.currentIndex ?? _currentIndex;
                                          });
                                          await _persistPlaybackSession();
                                          setModalState(() {});
                                        },
                                        itemBuilder: (context, index) {
                                          final queuedSong = _queue[index];
                                          final active = index == _currentIndex;
                                          return Container(
                                            key: ValueKey(
                                              'up-next-$index',
                                            ),
                                            margin: const EdgeInsets.only(
                                              bottom: 7,
                                            ),
                                            decoration: BoxDecoration(
                                              color: active
                                                  ? queueAccent.withValues(
                                                      alpha: 0.16,
                                                    )
                                                  : Colors.white.withValues(
                                                      alpha: 0.025,
                                                    ),
                                              borderRadius:
                                                  BorderRadius.circular(13),
                                              border: active
                                                  ? Border.all(
                                                      color: queueAccent
                                                          .withValues(
                                                    alpha: 0.52,
                                                  ))
                                                  : null,
                                            ),
                                            child: ListTile(
                                              dense: true,
                                              contentPadding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 2,
                                              ),
                                              leading: ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(7),
                                                child: _albumImage(
                                                  queuedSong.imageUrl,
                                                  48,
                                                ),
                                              ),
                                              title: Text(
                                                queuedSong.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: active
                                                      ? queueAccent
                                                      : Colors.white,
                                                  fontWeight: active
                                                      ? FontWeight.w800
                                                      : FontWeight.w600,
                                                ),
                                              ),
                                              subtitle: Text(
                                                queuedSong.artist,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  color: Colors.white70,
                                                  fontSize: 12,
                                                ),
                                              ),
                                              trailing: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  if (!active)
                                                    IconButton(
                                                      tooltip: 'Like song',
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      icon: Icon(
                                                        _isLiked(queuedSong)
                                                            ? Icons.favorite
                                                            : Icons.favorite_border,
                                                        color: _isLiked(queuedSong)
                                                            ? MuzixColors.crimsonRed
                                                            : Colors.white70,
                                                        size: 20,
                                                      ),
                                                      onPressed: () async {
                                                        await _toggleLike(queuedSong);
                                                        setModalState(() {});
                                                      },
                                                    )
                                                  else
                                                    Icon(
                                                      Icons.graphic_eq_rounded,
                                                      color: queueAccent,
                                                      size: 22,
                                                    ),
                                                  const SizedBox(width: 5),
                                                  ReorderableDragStartListener(
                                                    index: index,
                                                    child: const Icon(
                                                      Icons.drag_handle,
                                                      color: Colors.white70,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              onTap: () async {
                                                await _player.seek(
                                                  Duration.zero,
                                                  index: index,
                                                );
                                                await _playWithNotificationPermission();
                                                setModalState(() {});
                                              },
                                            ),
                                          );
                                        },
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ).whenComplete(() {
      queueSheetController.dispose();
      lyricsScrollController.dispose();
      unawaited(_saveCurrentSessionAsLastSession());
    });
  }

  Widget _buildLyricsPane(
    bool loading,
    LyricsResult? data,
    Duration pos,
    void Function(void Function()) setModalState,
    ScrollController scrollController,
    void Function(int) onActiveIndexChanged,
    VoidCallback onRetry,
  ) {
    if (loading) {
      return const Center(
        child: MuzixLoader(size: 64, label: 'Syncing lyrics...'),
      );
    }
    if (data == null || !data.hasAny) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lyrics_outlined, color: Colors.white54, size: 36),
              const SizedBox(height: 12),
              const Text(
                'Lyrics are unavailable right now.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.white70, fontSize: 15),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry lyrics'),
              ),
            ],
          ),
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
    int activeIdx = -1;
    for (int i = 0; i < data.syncedLines.length; i++) {
      if (pos + const Duration(milliseconds: 180) >= data.syncedLines[i].timestamp) {
        activeIdx = i;
      } else {
        break;
      }
    }
    onActiveIndexChanged(activeIdx);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep the first and last lyric centred when they become active.
        final verticalInset = constraints.maxHeight * 0.5;
        return ListView.builder(
          controller: scrollController,
          itemExtent: 88,
          padding: EdgeInsets.symmetric(
            vertical: verticalInset,
            horizontal: 18,
          ),
          itemCount: data.syncedLines.length,
          itemBuilder: (context, index) {
            final line = data.syncedLines[index];
            final isActive = index == activeIdx;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _player.seek(line.timestamp),
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeInOut,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: isActive ? 22 : 16,
                      height: 1.2,
                      fontWeight: isActive ? FontWeight.w900 : FontWeight.w600,
                      color: isActive ? Colors.white : Colors.white38,
                    ),
                    child: Text(
                      line.text,
                      maxLines: 2,
                      overflow: TextOverflow.clip,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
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
