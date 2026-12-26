import 'dart:convert';

import 'package:http/http.dart' as http;

import 'official_search_ranker.dart';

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
  String? artworkLocalPath;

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
    this.artworkLocalPath,
  });

  bool get isDownloaded => localPath != null && localPath!.isNotEmpty;

  String getStreamForQuality(String quality) {
    final selected = qualityUrls[quality];
    if (selected != null && selected.isNotEmpty) return selected;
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
        'artworkLocalPath': artworkLocalPath,
      };

  factory Song.fromSavedJson(Map<String, dynamic> json) => Song(
        id: json['id']?.toString() ?? '',
        title: json['title']?.toString() ?? 'Unknown Title',
        artist: json['artist']?.toString() ?? 'Unknown Artist',
        album: json['album']?.toString() ?? '',
        imageUrl: json['imageUrl']?.toString() ?? '',
        streamUrl: json['streamUrl']?.toString() ?? '',
        qualityUrls: _stringMap(json['qualityUrls']),
        durationSec: _toInt(json['durationSec']),
        playCount: _toInt(json['playCount']),
        localPath: json['localPath']?.toString(),
        artworkLocalPath: json['artworkLocalPath']?.toString(),
      );

  factory Song.fromApiJson(Map<String, dynamic> json) {
    final imageUrl = _readImageUrl(
      json['image'] ?? json['images'] ?? json['thumbnail'],
    );

    final qualityUrls = <String, String>{};
    final rawDownloads = json['downloadUrl'] ??
        json['download_url'] ??
        json['downloadUrls'] ??
        json['audio'];

    if (rawDownloads is List) {
      for (final entry in rawDownloads) {
        if (entry is! Map) continue;
        final quality = entry['quality']?.toString().trim() ?? '';
        final url = (entry['url'] ?? entry['link'] ?? entry['downloadUrl'])
                ?.toString()
                .trim() ??
            '';
        if (url.isNotEmpty) {
          final normalizedQuality = quality.isEmpty
              ? 'unknown'
              : (RegExp(r'^\d+$').hasMatch(quality)
                  ? '${quality}kbps'
                  : quality);
          qualityUrls[normalizedQuality] = url;
        }
      }
    } else if (rawDownloads is Map) {
      rawDownloads.forEach((key, value) {
        if (value is String && value.trim().isNotEmpty) {
          final quality = key.toString();
          qualityUrls[quality] = value.trim();
        } else if (value is Map) {
          final url = (value['url'] ?? value['link'])?.toString().trim() ?? '';
          if (url.isNotEmpty) qualityUrls[key.toString()] = url;
        }
      });
    } else if (rawDownloads is String && rawDownloads.trim().isNotEmpty) {
      qualityUrls['default'] = rawDownloads.trim();
    }

    final directStream = (json['streamUrl'] ??
                json['stream_url'] ??
                json['mediaUrl'] ??
                json['media_url'])
            ?.toString()
            .trim() ??
        '';
    final streamUrl = directStream.isNotEmpty
        ? directStream
        : _bestQualityUrl(qualityUrls);

    final rawArtists = json['artists'];
    var artistName = '';
    if (rawArtists is Map && rawArtists['primary'] is List) {
      final primary = rawArtists['primary'] as List;
      artistName = primary
          .whereType<Map>()
          .map((artist) => artist['name']?.toString() ?? '')
          .where((name) => name.isNotEmpty)
          .join(', ');
    }
    if (artistName.isEmpty) {
      artistName = (json['primaryArtists'] ??
                  json['artist'] ??
                  json['subtitle'] ??
                  'Unknown Artist')
              .toString()
          .trim();
    }

    final rawAlbum = json['album'];
    final albumName = rawAlbum is Map
        ? (rawAlbum['name'] ?? rawAlbum['title'] ?? '').toString()
        : (rawAlbum?.toString() ?? '');

    return Song(
      id: (json['id'] ?? json['songId'] ?? '').toString(),
      title: _cleanHtml(
        (json['name'] ?? json['title'] ?? 'Unknown Title').toString(),
      ),
      artist: _cleanHtml(artistName),
      album: _cleanHtml(albumName),
      imageUrl: imageUrl,
      streamUrl: streamUrl,
      qualityUrls: qualityUrls,
      durationSec: _toInt(json['duration']),
      playCount: _toInt(json['playCount'] ?? json['play_count']),
    );
  }

  static String _readImageUrl(dynamic rawImage) {
    if (rawImage is String) return rawImage.trim();
    if (rawImage is Map) {
      return (rawImage['url'] ?? rawImage['link'] ?? rawImage['src'])
              ?.toString()
              .trim() ??
          '';
    }
    if (rawImage is List) {
      for (final image in rawImage.reversed) {
        if (image is String && image.trim().isNotEmpty) return image.trim();
        if (image is Map) {
          final url = (image['url'] ?? image['link'] ?? image['src'])
                  ?.toString()
                  .trim() ??
              '';
          if (url.isNotEmpty) return url;
        }
      }
    }
    return '';
  }

  static String _bestQualityUrl(Map<String, String> urls) {
    if (urls.isEmpty) return '';
    for (final quality in ['320kbps', '320', '160kbps', '160', '96kbps', '96']) {
      final url = urls[quality];
      if (url != null && url.isNotEmpty) return url;
    }
    return urls.values.last;
  }

  static Map<String, String> _stringMap(dynamic value) {
    if (value is! Map) return const {};
    return value.map((key, val) => MapEntry(key.toString(), val.toString()));
  }

  static int _toInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString().replaceAll(',', '') ?? '') ?? 0;
  }

  static String _cleanHtml(String text) {
    return text
        .replaceAll('&quot;', '"')
        .replaceAll('&amp;', '&')
        .replaceAll('&#039;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
  }
}

class MusicService {
  String? lastSearchError;
  bool lastSearchHadSuccessfulResponse = false;
  String? lastSearchProvider;
  String? lastSearchDiagnostic;

  // These are public community API deployments, not official JioSaavn endpoints.
  // Keep several independent hosts so one unavailable deployment does not blank
  // search for the whole app. The response parser accepts the documented envelope
  // used by the newer endpoint and the older saavn.dev-compatible envelope.
  static const List<String> _searchEndpoints = [
    'https://jio.shnwaz.dev/api/search/songs',
    'https://saavn.dev/api/search/songs',
    'https://saavn.bycomsolutions.com/api/search/songs',
    'https://jiosaavn-api-privatecvc2.vercel.app/search/songs',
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
    lastSearchProvider = null;
    lastSearchDiagnostic = null;
    if (cleanQuery.isEmpty) return [];

    var sawEmptySuccessfulResponse = false;
    var sawUnplayableResults = false;
    String? lastFailure;

    for (final endpoint in _searchEndpoints) {
      try {
        final baseUri = Uri.parse(endpoint);
        final uri = baseUri.replace(
          queryParameters: {
            'query': cleanQuery,
            'page': '0',
            'limit': '35',
          },
        );
        final response = await http.get(
          uri,
          headers: const {
            'Accept': 'application/json',
            'User-Agent': 'Muzix/2.0 (Android; Flutter)',
          },
        ).timeout(const Duration(seconds: 7));

        if (response.statusCode != 200) {
          lastFailure = 'HTTP ${response.statusCode}';
          continue;
        }

        final decoded = jsonDecode(response.body);
        if (decoded is! Map) {
          lastFailure = 'Unexpected response format';
          continue;
        }

        final results = _extractResults(Map<String, dynamic>.from(decoded));
        if (results == null) {
          lastFailure = 'The provider returned an unsupported response.';
          continue;
        }

        lastSearchHadSuccessfulResponse = true;
        if (results.isEmpty) {
          sawEmptySuccessfulResponse = true;
          continue;
        }

        final parsed = <Song>[];
        for (final item in results) {
          if (item is! Map) continue;
          try {
            final song = Song.fromApiJson(Map<String, dynamic>.from(item));
            if (song.id.isNotEmpty && song.streamUrl.isNotEmpty) {
              parsed.add(song);
            }
          } catch (_) {
            // Ignore a malformed individual result, not the whole search.
          }
        }

        if (parsed.isEmpty) {
          sawUnplayableResults = true;
          lastFailure = 'Search results did not include playable audio links.';
          continue;
        }

        final ranked = _filterAndRankOriginalSongs(parsed, cleanQuery, limit);
        if (ranked.isNotEmpty) {
          lastSearchProvider = baseUri.host;
          return ranked;
        }
        sawEmptySuccessfulResponse = true;
      } catch (error) {
        lastFailure = error.toString();
      }
    }

    if (sawUnplayableResults) {
      lastSearchError =
          'The music provider returned songs without playable links. Please try again later.';
    } else if (sawEmptySuccessfulResponse) {
      lastSearchError =
          'The music providers responded but returned no songs. This may be a temporary catalogue problem.';
    } else {
      lastSearchError =
          'Could not reach a music provider. Your internet may still be working; please retry in a moment.';
    }

    // Keep technical detail available for debugging without exposing it in UI.
    lastSearchDiagnostic = lastFailure;
    return [];
  }

  List<dynamic>? _extractResults(Map<String, dynamic> response) {
    final data = response['data'];
    if (data is Map) {
      final results = data['results'] ?? data['songs'] ?? data['items'];
      if (results is List) return results;
      final nestedData = data['data'];
      if (nestedData is List) return nestedData;
      if (nestedData is Map && nestedData['results'] is List) {
        return nestedData['results'] as List;
      }
    }
    if (data is List) return data;
    final rootResults = response['results'] ?? response['songs'];
    if (rootResults is List) return rootResults;
    return null;
  }

  List<Song> _filterAndRankOriginalSongs(
    List<Song> songs,
    String query,
    int limit,
  ) {
    final qLower = query.toLowerCase();
    final userWantsDerivative =
        _derivativeKeywords.any((keyword) => qLower.contains(keyword));

    final musicOnly = songs.where((song) {
      final combined = '${song.title} ${song.album} ${song.artist}'.toLowerCase();
      if (_nonMusicKeywords.any((keyword) => combined.contains(keyword))) {
        return false;
      }
      if (song.durationSec > 720) return false;
      return true;
    }).toList();

    int scoreSong(Song song) {
      final title = song.title.toLowerCase().trim();
      final baseTitle = title.split('(').first.split('-').first.trim();
      var score = 0;

      if (title == qLower || baseTitle == qLower) {
        score += 1000;
      } else if (baseTitle.startsWith(qLower)) {
        score += 600;
      } else if (title.contains(qLower)) {
        score += 350;
      }

      if (title.contains('official audio') || title.contains('official video')) {
        score += 45;
      }
      if (!userWantsDerivative) {
        final combined = '${song.title} ${song.album}'.toLowerCase();
        if (_derivativeKeywords.any((keyword) => combined.contains(keyword))) {
          score -= 700;
        }
      }
      score += (song.playCount ~/ 100000).clamp(0, 250).toInt();
      return score;
    }

    musicOnly.sort((a, b) => scoreSong(b).compareTo(scoreSong(a)));
    final officialRanked = rankOfficialTracksFirst<Song>(
      musicOnly,
      query: query,
      extract: (song) => SearchTrackCandidate(
        id: song.id,
        title: song.title,
        artist: song.artist,
        channelOrLabel: song.album,
        duration: song.durationSec > 0
            ? Duration(seconds: song.durationSec)
            : null,
        artworkUrl: song.imageUrl,
      ),
    );
    return deduplicateSearchTracks<Song>(
      officialRanked,
      extract: (song) => SearchTrackCandidate(
        id: song.id,
        title: song.title,
        artist: song.artist,
        channelOrLabel: song.album,
        duration: song.durationSec > 0
            ? Duration(seconds: song.durationSec)
            : null,
        artworkUrl: song.imageUrl,
      ),
    ).take(limit).toList();
  }
  /// Fetches songs from actual Malayalam-labelled editorial playlists rather
  /// than treating an ordinary keyword search as a chart.
  Future<List<Song>> fetchRegionalQuickPicks({int limit = 8}) async {
    final hosts = [
      'https://saavn.dev',
      'https://saavn.bycomsolutions.com',
      'https://jio.shnwaz.dev',
    ];
    for (final host in hosts) {
      try {
        final searchUri = Uri.parse('$host/api/search/playlists').replace(
          queryParameters: {'query': 'Malayalam hits', 'page': '0', 'limit': '20'},
        );
        final response = await http.get(searchUri, headers: const {
          'Accept': 'application/json',
          'User-Agent': 'Muzix/2.0 (Android; Flutter)',
        }).timeout(const Duration(seconds: 7));
        if (response.statusCode != 200) continue;
        final decoded = jsonDecode(response.body);
        if (decoded is! Map) continue;
        final data = decoded['data'];
        final candidates = data is Map && data['results'] is List
            ? data['results'] as List
            : <dynamic>[];
        final regional = candidates.whereType<Map>().where((playlist) {
          final title = (playlist['name'] ?? playlist['title'] ?? '').toString().toLowerCase();
          final language = (playlist['language'] ?? '').toString().toLowerCase();
          return language.contains('malayalam') || title.contains('malayalam');
        }).take(3).toList();
        for (final playlist in regional) {
          final id = (playlist['id'] ?? playlist['listid'] ?? '').toString();
          if (id.isEmpty) continue;
          final detailsUri = Uri.parse('$host/api/playlists').replace(
            queryParameters: {'id': id, 'page': '0', 'limit': '30'},
          );
          final detailsResponse = await http.get(detailsUri, headers: const {
            'Accept': 'application/json',
            'User-Agent': 'Muzix/2.0 (Android; Flutter)',
          }).timeout(const Duration(seconds: 7));
          if (detailsResponse.statusCode != 200) continue;
          final detailsDecoded = jsonDecode(detailsResponse.body);
          if (detailsDecoded is! Map) continue;
          final detailsData = detailsDecoded['data'];
          final rawSongs = detailsData is Map
              ? (detailsData['songs'] ?? detailsData['results'] ?? detailsData['list'])
              : null;
          if (rawSongs is! List) continue;
          final songs = <Song>[];
          for (final raw in rawSongs) {
            if (raw is! Map) continue;
            try {
              final song = Song.fromApiJson(Map<String, dynamic>.from(raw));
              if (song.id.isNotEmpty && song.streamUrl.isNotEmpty) songs.add(song);
            } catch (_) {}
          }
          if (songs.isNotEmpty) {
            return deduplicateSearchTracks<Song>(
              songs,
              extract: (song) => SearchTrackCandidate(
                id: song.id,
                title: song.title,
                artist: song.artist,
                artworkUrl: song.imageUrl,
              ),
            ).take(limit).toList();
          }
        }
      } catch (_) {
        // Try the next compatible public API host.
      }
    }
    return [];
  }

}
