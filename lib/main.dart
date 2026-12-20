import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'lyrics_service.dart';
import 'music_service.dart';
import 'muzix_audio_handler.dart';
import 'muzix_theme_and_loader.dart';
import 'package:just_audio_background/just_audio_background.dart';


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
    await _player.setAudioSource(
      ConcatenatingAudioSource(
        children: _queue.map((song) {
          final savedLocal = _getLocalPath(song.id) ?? song.localPath;
          final uri = (savedLocal != null && File(savedLocal).existsSync())
              ? Uri.file(savedLocal)
              : Uri.parse(song.getStreamForQuality(_streamQuality));

          return AudioSource.uri(
            uri,
            tag: MediaItem(
              id: song.id,
              title: song.title,
              artist: song.artist,
              album: song.album.isNotEmpty ? song.album : 'Muzix',
              artUri: song.imageUrl.startsWith('http')
                  ? Uri.tryParse(song.imageUrl)
                  : null,
            ),
          );
        }).toList(),
      ),
      initialIndex: index,
    );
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
  // ==================== TAB 1: SPOTIFY HOME + LAST SESSION ====================
  Widget _buildHomeTab() {
    final chips = ['All', 'Music', 'Trending', 'Pop'];
    return SafeArea(
      child: RefreshIndicator(
        color: MuzixColors.crimsonRed,
        onRefresh: _loadHomeData,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 98),
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: MuzixColors.brandGradient,
                  ),
                  child: const Center(
                    child: Text(
                      'M',
                      style: TextStyle(
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                          fontSize: 16),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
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
                          fontSize: 22, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 36,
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
                        onPressed: () {
                          _searchController.clear();
                          setState(() => _searchResults = []);
                        },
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
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              gradient: MuzixColors.brandGradient,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                const Icon(Icons.offline_pin, color: Colors.white, size: 30),
                const SizedBox(width: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Saved & Offline Music',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      '${_savedSongs.length} saved • ${_savedSongs.where((s) => s.isDownloaded).length} offline',
                      style:
                          const TextStyle(color: Colors.white, fontSize: 13),
                    ),
                  ],
                ),
              ],
            ),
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
          const SizedBox(height: 14),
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
          _sectionHeader('Audio, Crossfade & Data Saver'),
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
            title: Text('Smooth Crossfade (${_crossfadeSeconds}s)'),
            subtitle: Slider(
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
          SwitchListTile(
            activeThumbColor: MuzixColors.warmAmber,
            title: const Text('Show Download Button on Mini-Player'),
            value: _miniShowDownload,
            onChanged: (v) {
              setState(() => _miniShowDownload = v);
              _saveSetting('miniShowDownload', v);
            },
          ),
          SwitchListTile(
            activeThumbColor: MuzixColors.warmAmber,
            title: const Text('Show Heart Button on Mini-Player'),
            value: _miniShowLike,
            onChanged: (v) {
              setState(() => _miniShowLike = v);
              _saveSetting('miniShowLike', v);
            },
          ),
          SwitchListTile(
            activeThumbColor: MuzixColors.warmAmber,
            title: const Text('Show Next Button on Mini-Player'),
            value: _miniShowNext,
            onChanged: (v) {
              setState(() => _miniShowNext = v);
              _saveSetting('miniShowNext', v);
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
            const MuzixLoader(size: 24)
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
        ],
      ),
      onTap: () => _playFromList(list, index),
    );
  }

  // ==================== CUSTOMIZABLE FLOATING MINI-PLAYER ====================
  Widget _buildFloatingMiniPlayer() {
    final song = _currentSong!;
    final progress = _duration.inMilliseconds > 0
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final downloaded = _getLocalPath(song.id) != null || song.isDownloaded;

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
                  if (_miniShowDownload)
                    IconButton(
                      icon: Icon(
                        downloaded
                            ? Icons.check_circle
                            : Icons.download_for_offline_outlined,
                        color: downloaded
                            ? MuzixColors.cobaltBlue
                            : Colors.white70,
                        size: 20,
                      ),
                      onPressed: () => _downloadSong(song),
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
                      onPressed: () =>
                          _isPlaying ? _player.pause() : _player.play(),
                    ),
                  if (_miniShowNext)
                    IconButton(
                      icon: const Icon(Icons.skip_next,
                          color: Colors.white70, size: 24),
                      onPressed: () {
                        if (_player.hasNext) _player.seekToNext();
                      },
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
  void _openFullPlayerSheet() {
    bool showLyricsView = false;
    LyricsResult? lyricsData;
    bool loadingLyrics = false;
    String? loadedLyricsSongId;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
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
                  height: MediaQuery.of(context).size.height * 0.94,
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 28),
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
                    borderRadius:
                        BorderRadius.vertical(top: Radius.circular(22)),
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
                            isDownloaded ? 'PLAYING OFFLINE' : 'NOW PLAYING',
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
                                icon: Icon(
                                  isDownloaded
                                      ? Icons.check_circle
                                      : Icons.download_for_offline_outlined,
                                  color: isDownloaded
                                      ? MuzixColors.cobaltBlue
                                      : Colors.white,
                                ),
                                onPressed: () async {
                                  await _downloadSong(song);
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
                                        .clamp(0.0, 1.0);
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
                            onTap: () {
                              _player.playing ? _player.pause() : _player.play();
                              setModalState(() {});
                            },
                            child: Container(
                              width: 66,
                              height: 66,
                              decoration: const BoxDecoration(
                                gradient: MuzixColors.brandGradient,
                                shape: BoxShape.circle,
                              ),
                              child: (_player.processingState == ProcessingState.loading || _player.processingState == ProcessingState.buffering)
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
                          
                              setModalState(() {});
                            },
                          ),
                        ],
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
    int activeIdx = 0;
    for (int i = 0; i < data.syncedLines.length; i++) {
      if (pos >= data.syncedLines[i].timestamp) {
        activeIdx = i;
      } else {
        break;
      }
    }
    return ListView.builder(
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
    );
  }

  Widget _albumImage(String url, double size, {bool dataSaverImages = false}) {
    if (url.isEmpty) {
      return Container(
        width: size,
        height: size,
        color: const Color(0xFF202028),
        child: Icon(Icons.music_note, color: Colors.white54, size: size * 0.4),
      );
    }
    final displayUrl = dataSaverImages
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

  

                              
