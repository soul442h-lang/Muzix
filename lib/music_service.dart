import 'dart:convert';
import 'package:http/http.dart' as http;

class Song {
  final String id;
  final String title;
  final String artist;
  final String album;
  final String imageUrl;
  final String streamUrl;
  final Map<String, String> qualityUrls;
  final int durationSec;
  final int playCount;
  String? localPath;

  Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.imageUrl,
    required this.streamUrl,
    this.qualityUrls = const {},
    this.durationSec = 0,
    this.playCount = 0,
    this.localPath,
  });

  bool get isDownloaded => localPath != null && localPath!.isNotEmpty;

  String getStreamForQuality(String quality) {
    if (qualityUrls.containsKey(quality) && qualityUrls[quality]!.isNotEmpty) {
      return qualityUrls[quality]!;
    }
    return streamUrl;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        'imageUrl': imageUrl,
        'streamUrl': streamUrl,
        'qualityUrls': qualityUrls,
        'durationSec': durationSec,
        'playCount': playCount,
        'localPath': localPath,
      };

  factory Song.fromSavedJson(Map<String, dynamic> json) => Song(
        id: json['id'] ?? '',
        title: json['title'] ?? 'Unknown Title',
        artist: json['artist'] ?? 'Unknown Artist',
        album: json['album'] ?? '',
        imageUrl: json['imageUrl'] ?? '',
        streamUrl: json['streamUrl'] ?? '',
        qualityUrls: Map<String, String>.from(json['qualityUrls'] ?? {}),
        durationSec: json['durationSec'] ?? 0,
        playCount: json['playCount'] ?? 0,
        localPath: json['localPath'],
      );

  factory Song.fromApiJson(Map<String, dynamic> json) {
    String img = '';
    if (json['image'] is List && (json['image'] as List).isNotEmpty) {
      img = json['image'].last['url'] ?? json['image'].last['link'] ?? '';
    }

    String audio = '';
    final Map<String, String> qMap = {};
    if (json['downloadUrl'] is List && (json['downloadUrl'] as List).isNotEmpty) {
      final urls = json['downloadUrl'] as List;
      for (final u in urls) {
        final q = u['quality']?.toString() ?? '';
        final link = u['url']?.toString() ?? u['link']?.toString() ?? '';
        if (q.isNotEmpty && link.isNotEmpty) {
          qMap[q] = link;
        }
      }
      audio = qMap['320kbps'] ?? qMap['160kbps'] ?? qMap.values.last;
    }

    String artistName = 'Unknown Artist';
    if (json['artists'] is Map && json['artists']['primary'] is List) {
      final primary = json['artists']['primary'] as List;
      if (primary.isNotEmpty) {
        artistName = primary.map((a) => a['name']).join(', ');
      }
    } else if (json['primaryArtists'] != null) {
      artistName = json['primaryArtists'].toString();
    }

    String albumName = '';
    if (json['album'] is Map) {
      albumName = json['album']['name']?.toString() ?? '';
    }

    final dur = int.tryParse(json['duration']?.toString() ?? '0') ?? 0;
    final plays = int.tryParse(json['playCount']?.toString() ?? '0') ?? 0;

    return Song(
      id: json['id']?.toString() ?? '',
      title: _cleanHtml(json['name']?.toString() ?? 'Unknown Title'),
      artist: _cleanHtml(artistName),
      album: _cleanHtml(albumName),
      imageUrl: img,
      streamUrl: audio,
      qualityUrls: qMap,
      durationSec: dur,
      playCount: plays,
    );
  }

  static String _cleanHtml(String text) {
    return text
        .replaceAll('&quot;', '"')
        .replaceAll('&amp;', '&')
        .replaceAll('&#039;', "'");
  }
}

class MusicService {
  String? lastSearchError;
  bool lastSearchHadSuccessfulResponse = false;

  static const List<String> _baseUrls = [
    'https://saavn.dev/api',
    'https://jiosaavn-api-privatecvc2.vercel.app',
  ];

  static const List<String> _nonMusicKeywords = [
    'podcast',
    'audiobook',
    'audio book',
    'episode',
    'ep.',
    'chapter',
    'story',
    'stories',
    'summary',
    'interview',
    'speech',
    'lecture',
    'meditation',
    'sleep sounds',
    'asmr',
    'dialogue',
    'ringtone',
  ];

  static const List<String> _derivativeKeywords = [
    'slowed',
    'reverb',
    'lofi',
    'lo-fi',
    '8d',
    'karaoke',
    'instrumental',
    'ringtone',
    'cover',
    'mashup',
    'remix',
    'nightcore',
    'sped up',
  ];

  Future<List<Song>> searchSongs(String query, {int limit = 25}) async {
    final cleanQuery = query.trim();
    lastSearchError = null;
    lastSearchHadSuccessfulResponse = false;
    if (cleanQuery.isEmpty) return [];

    Object? lastError;
    for (final baseUrl in _baseUrls) {
      try {
        final uri = Uri.parse(
          '$baseUrl/search/songs?query=${Uri.encodeComponent(cleanQuery)}&limit=35',
        );
        final response = await http.get(uri).timeout(const Duration(seconds: 12));
        if (response.statusCode != 200) {
          lastError = 'Music server returned HTTP ${response.statusCode}.';
          continue;
        }

        final decoded = jsonDecode(response.body);
        if (decoded is! Map<String, dynamic>) {
          lastError = 'The music server returned an unexpected response.';
          continue;
        }
        lastSearchHadSuccessfulResponse = true;
        final data = decoded['data'];
        final results = data is Map ? data['results'] : null;
        if (results is! List || results.isEmpty) return [];

        final parsed = results
            .whereType<Map>()
            .map((item) => Song.fromApiJson(Map<String, dynamic>.from(item)))
            .where((song) => song.id.isNotEmpty && song.streamUrl.isNotEmpty)
            .toList();
        return _filterAndRankOriginalSongs(parsed, cleanQuery, limit);
      } catch (error) {
        lastError = error;
      }
    }

    if (!lastSearchHadSuccessfulResponse) {
      lastSearchError = lastError is http.ClientException
          ? 'Could not connect to the music service. Check your internet connection.'
          : 'Unable to reach the music service. Please try again.';
    }
    return [];
  }

  List<Song> _filterAndRankOriginalSongs(
      List<Song> songs, String query, int limit) {
    final qLower = query.toLowerCase();
    final userWantsDerivative =
        _derivativeKeywords.any((kw) => qLower.contains(kw));

    final musicOnly = songs.where((song) {
      final combined =
          '${song.title} ${song.album}${song.artist}'.toLowerCase();
      if (_nonMusicKeywords.any((kw) => combined.contains(kw))) {
        return false;
      }
      if (song.durationSec > 720) {
        return false;
      }
      return true;
    }).toList();

    int scoreSong(Song s) {
      int score = 0;
      final tLower = s.title.toLowerCase().trim();
      final baseTitle = tLower.split('(').first.split('-').first.trim();

      if (tLower == qLower || baseTitle == qLower) {
        score += 1000;
      } else if (baseTitle.startsWith(qLower)) {
        score += 600;
      } else if (tLower.contains(qLower)) {
        score += 350;
      }

      if (tLower.contains('from "') || tLower.contains('original')) {
        score += 150;
      }

      if (!userWantsDerivative) {
        final combined = '${s.title}${s.album}'.toLowerCase();
        if (_derivativeKeywords.any((kw) => combined.contains(kw))) {
          score -= 700;
        }
      }

      score += (s.playCount ~/ 100000).clamp(0, 250);
      return score;
    }

    musicOnly.sort((a, b) => scoreSong(b).compareTo(scoreSong(a)));
    return musicOnly.take(limit).toList();
  }
}
