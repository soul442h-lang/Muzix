import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:audio_session/audio_session.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'music_service.dart';
import 'splash_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
          primary: Color(0xFF1ED760),
          secondary: Color(0xFFE50914),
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
  final AudioPlayer _player = AudioPlayer();
  final TextEditingController _searchController = TextEditingController();

  int _selectedTab = 0;
  String _selectedChip = 'All';

  // Home Sections
  List<Song> _trendingSongs = [];
  List<Song> _madeForYou = [];
  List<Song> _chillMix = [];
  bool _homeLoading = true;

  // Search State
  List<Song> _searchResults = [];
  bool _searchLoading = false;

  // Library (Liked Songs)
  List<Song> _likedSongs = [];

  // Active Queue & Player State
  List<Song> _queue = [];
  int _currentIndex = -1;
  bool _isPlaying = false;
  bool _isShuffle = false;
  bool _isRepeat = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  Song? get _currentSong =>
      (_currentIndex >= 0 && _currentIndex < _queue.length)
          ? _queue[_currentIndex]
          : null;

  @override
  void initState() {
    super.initState();
    _initAudio();
    _loadLikedSongs();
    _loadHomeData();
  }

  Future<void> _initAudio() async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());

    _player.playerStateStream.listen((state) {
      if (!mounted) return;
      setState(() => _isPlaying = state.playing);
      if (state.processingState == ProcessingState.completed) {
        _playNext();
      }
    });

    _player.positionStream.listen((pos) {
      if (mounted) setState(() => _position = pos);
    });

    _player.durationStream.listen((dur) {
      if (mounted && dur != null) setState(() => _duration = dur);
    });
  }

  Future<void> _loadLikedSongs() async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList('liked_songs') ?? [];
    if (mounted) {
      setState(() {
        _likedSongs = rawList
            .map((e) => Song.fromSavedJson(jsonDecode(e)))
            .toList();
      });
    }
  }

  Future<void> _toggleLike(Song song) async {
    final prefs = await SharedPreferences.getInstance();
    final exists = _likedSongs.any((s) => s.id == song.id);
    setState(() {
      if (exists) {
        _likedSongs.removeWhere((s) => s.id == song.id);
      } else {
        _likedSongs.insert(0, song);
      }
    });
    final encoded = _likedSongs.map((s) => jsonEncode(s.toJson())).toList();
    await prefs.setStringList('liked_songs', encoded);
  }

  bool _isLiked(Song song) => _likedSongs.any((s) => s.id == song.id);

  Future<void> _loadHomeData() async {
    setState(() => _homeLoading = true);
    final results = await Future.wait([
      _musicService.searchSongs('Top Trending Hits 2026', limit: 12),
      _musicService.searchSongs('Arijit Singh Pritam Melodies', limit: 10),
      _musicService.searchSongs('Lofi Chill English Pop', limit: 10),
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

  Future<void> _playFromList(List<Song> list, int index) async {
    if (list.isEmpty || index < 0 || index >= list.length) return;
    setState(() {
      _queue = List.from(list);
      _currentIndex = index;
    });
    await _startCurrentTrack();
  }

  Future<void> _startCurrentTrack() async {
    final song = _currentSong;
    if (song == null) return;
    try {
      await _player.setUrl(song.streamUrl);
      await _player.play();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFF282828),
            content: Text('Could not play "${song.title}"'),
          ),
        );
      }
    }
  }

  Future<void> _playNext() async {
    if (_queue.isEmpty) return;
    if (_isRepeat) {
      await _player.seek(Duration.zero);
      await _player.play();
      return;
    }
    int nextIndex;
    if (_isShuffle && _queue.length > 1) {
      nextIndex = Random().nextInt(_queue.length);
    } else {
      nextIndex = (_currentIndex + 1) % _queue.length;
    }
    setState(() => _currentIndex = nextIndex);
    await _startCurrentTrack();
  }

  Future<void> _playPrevious() async {
    if (_queue.isEmpty) return;
    if (_position.inSeconds > 4) {
      await _player.seek(Duration.zero);
      return;
    }
    final prevIndex = (_currentIndex - 1 + _queue.length) % _queue.length;
    setState(() => _currentIndex = prevIndex);
    await _startCurrentTrack();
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
    _player.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          // Active Tab Screen
          IndexedStack(
            index: _selectedTab,
            children: [
              _buildHomeTab(),
              _buildSearchTab(),
              _buildLibraryTab(),
            ],
          ),

          // Floating Spotify Mini-Player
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
        backgroundColor: const Color(0xFF121212),
        selectedItemColor: Colors.white,
        unselectedItemColor: Colors.white54,
        currentIndex: _selectedTab,
        type: BottomNavigationBarType.fixed,
        selectedFontSize: 11,
        unselectedFontSize: 11,
        onTap: (i) => setState(() => _selectedTab = i),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            activeIcon: Icon(Icons.home_filled),
            label: 'Home',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.search),
            activeIcon: Icon(Icons.search, weight: 700),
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

  // ==================== TAB 1: SPOTIFY HOME ====================
  Widget _buildHomeTab() {
    final chips = ['All', 'Music', 'Trending', 'Chill'];
    return SafeArea(
      child: RefreshIndicator(
        color: const Color(0xFF1ED760),
        onRefresh: _loadHomeData,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 95),
          children: [
            // Header Row
            Row(
              children: [
                CircleAvatar(
                  radius: 17,
                  backgroundColor: const Color(0xFFE50914),
                  child: const Text(
                    'M',
                    style: TextStyle(
                        fontWeight: FontWeight.w900, color: Colors.white),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  _greetingText(),
                  style: const TextStyle(
                      fontSize: 23, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Spotify Filter Chips
            SizedBox(
              height: 34,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: chips.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final chip = chips[index];
                  final active = _selectedChip == chip;
                  return ChoiceChip(
                    label: Text(chip),
                    selected: active,
                    showCheckmark: false,
                    selectedColor: const Color(0xFF1ED760),
                    backgroundColor: const Color(0xFF282828),
                    labelStyle: TextStyle(
                      color: active ? Colors.black : Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                    onSelected: (_) => setState(() => _selectedChip = chip),
                  );
                },
              ),
            ),
            const SizedBox(height: 18),

            if (_homeLoading)
              const Padding(
                padding: EdgeInsets.only(top: 80),
                child: Center(
                  child: CircularProgressIndicator(color: Color(0xFF1ED760)),
                ),
              )
            else ...[
              // 2-Column Spotify Quick-Pick Grid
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
                          color: const Color(0xFF282828),
                          borderRadius: BorderRadius.circular(6),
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
                                      ? const Color(0xFF1ED760)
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
                const SizedBox(height: 24),
              ],

              // Horizontal Shelves
              if (_selectedChip == 'All' || _selectedChip == 'Trending')
                _buildHorizontalShelf('Trending Now', _trendingSongs),

              if (_selectedChip == 'All' || _selectedChip == 'Music')
                _buildHorizontalShelf('Made For You', _madeForYou),

              if (_selectedChip == 'All' || _selectedChip == 'Chill')
                _buildHorizontalShelf('Chill & Late Night Mix', _chillMix),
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
                              ? const Color(0xFF1ED760)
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

  // ==================== TAB 2: SPOTIFY SEARCH ====================
  Widget _buildSearchTab() {
    final genres = [
      {'title': 'Bollywood', 'query': 'Bollywood Hits 2026', 'color': 0xFFE13300},
      {'title': 'Pop', 'query': 'Top Global Pop', 'color': 0xFF1E3264},
      {'title': 'Indie', 'query': 'Indian Indie Acoustic', 'color': 0xFF608108},
      {'title': 'Hip-Hop', 'query': 'Desi Hip Hop Rap', 'color': 0xFFBA5D07},
      {'title': 'Chill', 'query': 'Chill Lofi Beats', 'color': 0xFF8D67AB},
      {'title': 'Workout', 'query': 'High Energy Workout', 'color': 0xFF777777},
      {'title': 'Romance', 'query': 'Romantic Love Songs', 'color': 0xFFDC148C},
      {'title': 'Party', 'query': 'Dance Party Club', 'color': 0xFF0D73EC},
    ];

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Text(
              'Search',
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchController,
              style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w600),
              textInputAction: TextInputAction.search,
              onSubmitted: _performSearch,
              decoration: InputDecoration(
                hintText: 'What do you want to listen to?',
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
                    child: CircularProgressIndicator(color: Color(0xFF1ED760)),
                  )
                : _searchResults.isNotEmpty
                    ? ListView.builder(
                        padding: const EdgeInsets.only(bottom: 95),
                        itemCount: _searchResults.length,
                        itemBuilder: (context, index) =>
                            _buildSongTile(_searchResults, index),
                      )
                    : GridView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 95),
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

  // ==================== TAB 3: YOUR LIBRARY ====================
  Widget _buildLibraryTab() {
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
                if (_likedSongs.isNotEmpty)
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1ED760),
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    onPressed: () => _playFromList(_likedSongs, 0),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Play All',
                        style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
              ],
            ),
          ),
          // Liked Songs Banner Card
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF450AF5), Color(0xFF8E8EE5)],
              ),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                const Icon(Icons.favorite, color: Colors.white, size: 32),
                const SizedBox(width: 14),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Liked Songs',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    Text(
                      '${_likedSongs.length} saved tracks',
                      style: const TextStyle(color: Colors.white70),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: _likedSongs.isEmpty
                ? const Center(
                    child: Text(
                      'Tap the heart icon on any song to save it here.',
                      style: TextStyle(color: Colors.white60),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 95),
                    itemCount: _likedSongs.length,
                    itemBuilder: (context, index) =>
                        _buildSongTile(_likedSongs, index),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSongTile(List<Song> list, int index) {
    final song = list[index];
    final isSelected = _currentSong?.id == song.id;
    final liked = _isLiked(song);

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
          color: isSelected ? const Color(0xFF1ED760) : Colors.white,
        ),
      ),
      subtitle: Text(
        song.artist,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white60, fontSize: 12),
      ),
      trailing: IconButton(
        icon: Icon(
          liked ? Icons.favorite : Icons.favorite_border,
          color: liked ? const Color(0xFF1ED760) : Colors.white54,
        ),
        onPressed: () => _toggleLike(song),
      ),
      onTap: () => _playFromList(list, index),
    );
  }

  // ==================== FLOATING MINI-PLAYER ====================
  Widget _buildFloatingMiniPlayer() {
    final song = _currentSong!;
    final progress = _duration.inMilliseconds > 0
        ? (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return GestureDetector(
      onTap: _openFullPlayerSheet,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF26262C),
          borderRadius: BorderRadius.circular(10),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.5),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 6),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: _albumImage(song.imageUrl, 42),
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
                    icon: Icon(
                      _isLiked(song) ? Icons.favorite : Icons.favorite_border,
                      color: _isLiked(song)
                          ? const Color(0xFF1ED760)
                          : Colors.white70,
                      size: 22,
                    ),
                    onPressed: () => _toggleLike(song),
                  ),
                  IconButton(
                    icon: Icon(
                      _isPlaying ? Icons.pause : Icons.play_arrow,
                      color: Colors.white,
                      size: 28,
                    ),
                    onPressed: () =>
                        _isPlaying ? _player.pause() : _player.play(),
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
                valueColor:
                    const AlwaysStoppedAnimation<Color>(Color(0xFF1ED760)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== FULL-SCREEN NOW PLAYING SHEET ====================
  void _openFullPlayerSheet() {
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

                return Container(
                  height: MediaQuery.of(context).size.height * 0.94,
                  padding: const EdgeInsets.fromLTRB(24, 18, 24, 32),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0xFF3A1C24),
                        Color(0xFF181818),
                        Color(0xFF121212),
                      ],
                    ),
                    borderRadius:
                        BorderRadius.vertical(top: Radius.circular(22)),
                  ),
                  child: Column(
                    children: [
                      // Top Bar
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.keyboard_arrow_down,
                                size: 32),
                            onPressed: () => Navigator.pop(context),
                          ),
                          const Text(
                            'NOW PLAYING',
                            style: TextStyle(
                              fontSize: 12,
                              letterSpacing: 1.8,
                              fontWeight: FontWeight.bold,
                              color: Colors.white70,
                            ),
                          ),
                          const SizedBox(width: 48),
                        ],
                      ),
                      const Spacer(),

                      // Large Album Cover
                      ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: _albumImage(song.imageUrl, 290),
                      ),
                      const Spacer(),

                      // Song Info + Heart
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
                                      fontSize: 22,
                                      fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  song.artist,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontSize: 15, color: Colors.white70),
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
                                  ? const Color(0xFF1ED760)
                                  : Colors.white,
                            ),
                            onPressed: () async {
                              await _toggleLike(song);
                              setModalState(() {});
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),

                      // Seek Slider
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6),
                          trackHeight: 3.5,
                        ),
                        child: Slider(
                          activeColor: Colors.white,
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
                      const SizedBox(height: 16),

                      // Playback Controls
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            icon: Icon(
                              Icons.shuffle,
                              color: _isShuffle
                                  ? const Color(0xFF1ED760)
                                  : Colors.white70,
                            ),
                            onPressed: () {
                              setState(() => _isShuffle = !_isShuffle);
                              setModalState(() {});
                            },
                          ),
                          IconButton(
                            iconSize: 38,
                            icon: const Icon(Icons.skip_previous_rounded),
                            onPressed: () async {
                              await _playPrevious();
                              setModalState(() {});
                            },
                          ),
                          GestureDetector(
                            onTap: () {
                              _isPlaying ? _player.pause() : _player.play();
                              setModalState(() {});
                            },
                            child: Container(
                              width: 66,
                              height: 66,
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                _isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: Colors.black,
                                size: 40,
                              ),
                            ),
                          ),
                          IconButton(
                            iconSize: 38,
                            icon: const Icon(Icons.skip_next_rounded),
                            onPressed: () async {
                              await _playNext();
                              setModalState(() {});
                            },
                          ),
                          IconButton(
                            icon: Icon(
                              Icons.repeat,
                              color: _isRepeat
                                  ? const Color(0xFF1ED760)
                                  : Colors.white70,
                            ),
                            onPressed: () {
                              setState(() => _isRepeat = !_isRepeat);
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
  }

  Widget _albumImage(String url, double size) {
    if (url.isEmpty) {
      return Container(
        width: size,
        height: size,
        color: const Color(0xFF282828),
        child: Icon(Icons.music_note, color: Colors.white54, size: size * 0.4),
      );
    }
    return Image.network(
      url,
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(
        width: size,
        height: size,
        color: const Color(0xFF282828),
        child: Icon(Icons.music_note, color: Colors.white54, size: size * 0.4),
      ),
    );
  }
}
