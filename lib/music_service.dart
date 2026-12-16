import 'dart:convert';
import 'package:http/http.dart' as http;

class Song {
  final String id;
  final String title;
  final String artist;
  final String album;
  final String imageUrl;
  final String streamUrl;

  Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    required this.imageUrl,
    required this.streamUrl,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        'imageUrl': imageUrl,
        'streamUrl': streamUrl,
      };

  factory Song.fromSavedJson(Map<String, dynamic> json) => Song(
        id: json['id'] ?? '',
        title: json['title'] ?? 'Unknown Title',
        artist: json['artist'] ?? 'Unknown Artist',
        album: json['album'] ?? '',
        imageUrl: json['imageUrl'] ?? '',
        streamUrl: json['streamUrl'] ?? '',
      );

  factory Song.fromApiJson(Map<String, dynamic> json) {
    String img = '';
    if (json['image'] is List && (json['image'] as List).isNotEmpty) {
      img = json['image'].last['url'] ?? json['image'].last['link'] ?? '';
    }

    String audio = '';
    if (json['downloadUrl'] is List && (json['downloadUrl'] as List).isNotEmpty) {
      final urls = json['downloadUrl'] as List;
      final preferred = urls.firstWhere(
        (u) => u['quality'] == '320kbps' || u['quality'] == '160kbps',
        orElse: () => urls.last,
      );
      audio = preferred['url'] ?? preferred['link'] ?? '';
    }

    String artistName = 'Unknown Artist';
    if (json['artists'] != null && json['artists']['primary'] is List) {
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

    return Song(
      id: json['id']?.toString() ?? '',
      title: _cleanHtml(json['name']?.toString() ?? 'Unknown Title'),
      artist: _cleanHtml(artistName),
      album: _cleanHtml(albumName),
      imageUrl: img,
      streamUrl: audio,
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
  static const List<String> _baseUrls = [
    'https://saavn.dev/api',
    'https://jiosaavn-api-privatecvc2.vercel.app',
  ];

  Future<List<Song>> searchSongs(String query, {int limit = 20}) async {
    if (query.trim().isEmpty) return [];

    for (final baseUrl in _baseUrls) {
      try {
        final uri = Uri.parse(
            '$baseUrl/search/songs?query=${Uri.encodeComponent(query)}&limit=$limit');
        final response = await http.get(uri).timeout(const Duration(seconds: 8));

        if (response.statusCode == 200) {
          final decoded = jsonDecode(response.body);
          final results = decoded['data']?['results'] as List?;
          if (results != null && results.isNotEmpty) {
            return results
                .map((item) => Song.fromApiJson(item))
                .where((s) => s.streamUrl.isNotEmpty)
                .toList();
          }
        }
      } catch (_) {
        continue;
      }
    }
    return [];
  }
}
