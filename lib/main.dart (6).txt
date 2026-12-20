import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'lyrics_service.dart';
import 'music_service.dart';
import 'muzix_audio_handler.dart';
import 'muzix_theme_and_loader.dart';

final AudioPlayer _sharedPlayer = AudioPlayer();
MuzixAudioHandler? muzixAudioHandler;

Future<MuzixAudioHandler?> initAudioHandlerSafe(AudioPlayer sharedPlayer) async {
  try {
    return await AudioService.init(
      builder: () => MuzixAudioHandler(audioPlayer: sharedPlayer),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.muzix.channel.audio',
        androidNotificationChannelName: 'Muzix Playback',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
      ),
    ).timeout(const Duration(seconds: 5));
  } catch (_) {
    return null;
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await JustAudioBackground.init(
    androidNotificationChannelId: 'muzix.audio',
    androidNotificationChannelName: 'Playback',
    androidNotificationOngoing: false,
    androidStopForegroundOnPause: false,
    androidNotificationIcon: 'drawable/ic_stat_music',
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
  bool _homeLoading = true;

  // Search State
  List<Song> _searchResults = [];
  bool _searchLoading = false;

  // Library & Wrapped Stats
  List<Song> _savedSongs = [];
  final Set<String> _downloadingIds = {};
  int _totalListeningSeconds = 0;
  Map<String, int> _songPlayCounts = {};
  Map<String, String> _songTitlesCache = {};
  Map<String, int> _artistPlayCounts = {};
  Timer? _statsTimer;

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
    _initAudio();
    _loadPreferencesAndData();
    _startListeningTracker();
    _player.playbackEventStream.listen(
      (_) {},
      onError: (Object e, StackTrace s) async {
        if (!_player.hasNext) return;
        await _player.seekToNext();
        await _player.play();
      },
    );
  }

  void _startListeningTracker() {
    _statsTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (_isPlaying && _currentSong != null) {
        _totalListeningSeconds += 5;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt('wrapped_total_sec', _totalListeningSeconds);
      }
    });
  }

  Future<void> _initAudio() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());

    _player.playerStateStream.listen((state) {
      if (!mounted) return;
      setState(() {
        _isPlaying = state.playing;
        _isBuffering = state.processingState == ProcessingState.loading ||
            state.processingState == ProcessingState.buffering;
      });
    });

    _player.currentIndexStream.listen((idx) {
      if (mounted && idx != null && idx >= 0 && idx < _queue.length) {
        setState(() => _currentIndex = idx);
        _recordTrackPlay(_queue[idx]);
        if (muzixAudioHandler != null) {
          final current = _queue[idx];
          muzixAudioHandler!.mediaItem.add(
            MediaItem(
              id: current.id,
              title: current.title,
              artist: current.artist,
              album: current.album.isNotEmpty ? current.album : 'Muzix',
              artUri: current.imageUrl.isNotEmpty
                  ? Uri.tryParse(current.imageUrl)
                  : null,
            ),
          );
        }
      }
    });

    _player.positionStream.listen((pos) {
      if (!mounted) return;
      setState(() => _position = pos);
      _handleSmoothCrossfade(pos);
    });

    _player.durationStream.listen((dur) {
      if (mounted && dur != null) setState(() => _duration = dur);
    });
  }

  Future<void> _handleSmoothCrossfade(Duration pos) async {
    if (_crossfadeSeconds <= 0 ||
        !_isPlaying ||
        _duration.inSeconds <= _crossfadeSeconds + 2 ||
        !_player.hasNext) {
      return;
    }

    final remainingMs = _duration.inMilliseconds - pos.inMilliseconds;
    final fadeWindowMs = _crossfadeSeconds * 1000;

    if (remainingMs > 0 && remainingMs <= fadeWindowMs) {
      _isCrossfading = true;
      final ratio = (remainingMs / fadeWindowMs).clamp(0.05, 1.0);
      await _player.setVolume(ratio * _currentVolume);
    } else if (_isCrossfading && remainingMs > fadeWindowMs) {
      _isCrossfading = false;
      await _player.setVolume(_currentVolume);
    }
  }

  Future<void> _loadPreferencesAndData() async {
    final prefs = await SharedPreferences.getInstance();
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

    final rawSaved = prefs.getStringList('saved_songs_v2') ?? [];
    final loadedSaved = <Song>[];
    for (final item in rawSaved) {
      final s = Song.fromSavedJson(jsonDecode(item));
      if (s.localPath != null && !File(s.localPath!).existsSync()) {
        s.localPath = null;
      }
      loadedSaved.add(s);
    }

    final rawSession = prefs.getStringList('last_session_v1') ?? [];
    final loadedSession = rawSession
        .map((e) => Song.fromSavedJson(jsonDecode(e)))
        .toList();

    if (mounted) {
      setState(() {
        _savedSongs = loadedSaved;
        if (_loadLastSessionOnStart) {
          _lastSessionSongs = loadedSession;
        }
      });
    }

    await _loadHomeData();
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
    final prefs = await SharedPreferences.getInstance();
    final encoded = _savedSongs.map((s) => jsonEncode(s.toJson())).toList();
    await prefs.setStringList('saved_songs_v2', encoded);
  }

  Future<void> _toggleLike(Song song) async {
    final idx = _savedSongs.indexWhere((s) => s.id == song.id);
    setState(() {
      if (idx != -1) {
        if (!_savedSongs[idx].isDownloaded) {
          _savedSongs.removeAt(idx);
        }
      } else {
        _savedSongs.insert(0, song);
      }
    });
    await _persistSavedSongs();
  }

  bool _isLiked(Song song) => _savedSongs.any((s) => s.id == song.id);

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
      if (await file.exists()) {
        await file.delete();
      }
    }
    final idx = _savedSongs.indexWhere((s) => s.id == song.id);
    setState(() {
      song.localPath = null;
      if (idx != -1) {
        _savedSongs[idx].localPath = null;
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
    if (_downloadingIds.contains(song.id) || _getLocalPath(song.id) != null) {
      return;
    }

    setState(() => _downloadingIds.add(song.id));
    try {
      final dir = await getApplicationDocumentsDirectory();
      final filePath = '${dir.path}/muzix_${song.id}.m4a';
      final url = song.getStreamForQuality(_streamQuality);
      final response = await http
          .get(Uri.parse(url))
          .timeout(const Duration(seconds: 30));

      if (response.statusCode == 200) {
        final file = File(filePath);
        await file.writeAsBytes(response.bodyBytes);

        song.localPath = filePath;
        final existingIdx = _savedSongs.indexWhere((s) => s.id == song.id);
        setState(() {
          if (existingIdx != -1) {
            _savedSongs[existingIdx].localPath = filePath;
          } else {
            _savedSongs.insert(0, song);
          }
        });
        await _persistSavedSongs();

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: MuzixColors.cobaltBlue,
              content: Text(
                'Downloaded "${song.title}" for offline listening',
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.bold),
              ),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download failed: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _downloadingIds.remove(song.id));
      }
    }
  }

  Future<void> _loadHomeData() async {
    setState(() => _homeLoading = true);
    final results = await Future.wait([
      _musicService.searchSongs('Top Bollywood Hits 2026', limit: 12),
      _musicService.searchSongs('Arijit Singh Songs', limit: 10),
      _musicService.searchSongs('English Pop Hits', limit: 10),
    ]);
    if (mounted) {
      setState(() {
        _trendingSongs = results[0];
        _madeForYou = results[1];
        _chillMix = results[2];
        _homeLoading = false;
      });
    }
  }

  Future<void> _performSearch(String query) async {
    if (query.trim().isEmpty) return;
    setState(() => _searchLoading = true);
    final res = await _musicService.searchSongs(query, limit: 25);
    if (mounted) {
      setState(() {
        _searchResults = res;
        _searchLoading = false;
      });
    }
  }

  AudioSource _buildAudioSource(Song song) {
    final savedLocal = _getLocalPath(song.id) ?? song.localPath;
    final tag = MediaItem(
      id: song.id,
      album: song.album.isNotEmpty ? song.album : 'Muzix',
      title: song.title,
      artist: song.artist,
      artUri: song.imageUrl.isNotEmpty ? Uri.parse(song.imageUrl) : null,
    );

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
      await _player.setVolume(_currentVolume);
      final playlist = ConcatenatingAudioSource(
        useLazyPreparation: true,
        children: _queue.map(_buildAudioSource).toList(),
      );
      await _player.setAudioSource(playlist, initialIndex: index);
      await _player.play();
      _recordTrackPlay(_queue[index]);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Playback error: $e')),
        );
      }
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
}
