import 'dart:convert';
import 'package:http/http.dart' as http;

class Song {
  final String id;
  final String title;
  final String artist;
  final String imageUrl;
  final String streamUrl;

  Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.imageUrl,
    required this.streamUrl,
  });

  factory Song.fromJson(Map<String, dynamic> json) {
    // Extract highest quality image
    String img = '';
    if (json['image'] is List && (json['image'] as List).isNotEmpty) {
      img = json['image'].last['url'] ?? json['image'].last['link'] ?? '';
    }

    // Extract playable audio stream URL (96kbps or 160kbps/320kbps)
    String audio = '';
    if (json['downloadUrl'] is List && (json['downloadUrl'] as List).isNotEmpty) {
      final urls = json['downloadUrl'] as List;
      // Pick 160kbps or highest available
      final preferred = urls.firstWhere(
        (u) => u['quality'] == '160kbps' || u['quality'] == '320kbps',
        orElse: () => urls.last,
      );
      audio = preferred['url'] ?? preferred['link'] ?? '';
    }

    // Extract artist names
    String artistName = 'Unknown Artist';
    if (json['artists'] != null && json['artists']['primary'] is List) {
      final primary = json['artists']['primary'] as List;
      if (primary.isNotEmpty) {
        artistName = primary.map((a) => a['name']).join(', ');
      }
    } else if (json['primaryArtists'] != null) {
      artistName = json['primaryArtists'].toString();
    }

    return Song(
      id: json['id']?.toString() ?? '',
      title: _cleanHtml(json['name']?.toString() ?? 'Unknown Title'),
      artist: _cleanHtml(artistName),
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
  // Public JioSaavn API mirror endpoints
  static const List<String> _baseUrls = [
    'https://saavn.dev/api',
    'https://jiosaavn-api-privatecvc2.vercel.app',
  ];

  Future<List<Song>> searchSongs(String query) async {
    if (query.trim().isEmpty) return [];

    for (final baseUrl in _baseUrls) {
      try {
        final uri = Uri.parse(
            '$baseUrl/search/songs?query=${Uri.encodeComponent(query)}&limit=25');
        final response = await http.get(uri).timeout(const Duration(seconds: 8));

        if (response.statusCode == 200) {
          final decoded = jsonDecode(response.body);
          final results = decoded['data']?['results'] as List?;
          if (results != null && results.isNotEmpty) {
            return results
                .map((item) => Song.fromJson(item))
                .where((s) => s.streamUrl.isNotEmpty)
                .toList();
          }
        }
      } catch (_) {
        // Try next mirror if one fails
        continue;
      }
    }
    return [];
  }
}
