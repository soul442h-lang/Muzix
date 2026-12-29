import 'dart:convert';
import 'package:http/http.dart' as http;

class LyricLine {
  final Duration timestamp;
  final String text;

  LyricLine({required this.timestamp, required this.text});
}

class LyricsResult {
  final List<LyricLine> syncedLines;
  final String plainLyrics;

  LyricsResult({required this.syncedLines, required this.plainLyrics});

  bool get hasSynced => syncedLines.isNotEmpty;
  bool get hasAny => syncedLines.isNotEmpty || plainLyrics.trim().isNotEmpty;
}

class LyricsService {
  static final Map<String, LyricsResult> _cache = {};

  Future<LyricsResult> fetchLyrics(String title, String artist) async {
    final cleanTitle = title
        .replaceAll(RegExp(r'\\s*\\([^)]*\\)'), '')
        .replaceAll(RegExp(r'\\s*\\[[^]]*\\]'), '')
        .trim();
    final primaryArtist = artist.split(',').first.trim();
    final key = '${cleanTitle.toLowerCase()}::${primaryArtist.toLowerCase()}';
    if (_cache.containsKey(key)) return _cache[key]!;

    final client = http.Client();
    try {
      // Try LRCLIB's exact-match endpoint first; it is more reliable for
      // tracks whose search results contain alternate edits or covers.
      final exactUri = Uri.https('lrclib.net', '/api/get', {
        'track_name': cleanTitle,
        'artist_name': primaryArtist,
      });
      final exact = await client.get(exactUri, headers: {
        'User-Agent': 'MuzixApp/2.0 (Android)',
        'Accept': 'application/json',
      }).timeout(const Duration(seconds: 8));

      LyricsResult? result;
      if (exact.statusCode == 200) {
        final body = jsonDecode(exact.body);
        if (body is Map) result = _resultFromMap(body);
      }

      // Search fallback handles punctuation, remasters and provider aliases.
      if (result == null || !result.hasAny) {
        final searchUri = Uri.https('lrclib.net', '/api/search', {
          'track_name': cleanTitle,
          'artist_name': primaryArtist,
        });
        final response = await client.get(searchUri, headers: {
          'User-Agent': 'MuzixApp/2.0 (Android)',
          'Accept': 'application/json',
        }).timeout(const Duration(seconds: 8));

        if (response.statusCode == 200) {
          final decoded = jsonDecode(response.body);
          if (decoded is List) {
            final candidates = decoded.whereType<Map>().toList();
            candidates.sort((a, b) {
              int score(Map item) {
                final t = (item['trackName'] ?? '').toString().toLowerCase();
                final ar = (item['artistName'] ?? '').toString().toLowerCase();
                var value = 0;
                if (t == cleanTitle.toLowerCase()) value += 4;
                if (ar == primaryArtist.toLowerCase()) value += 3;
                if ((item['syncedLyrics'] ?? '').toString().trim().isNotEmpty) value += 2;
                if ((item['plainLyrics'] ?? '').toString().trim().isNotEmpty) value += 1;
                return value;
              }
              return score(b).compareTo(score(a));
            });
            for (final candidate in candidates) {
              final candidateResult = _resultFromMap(candidate);
              if (candidateResult.hasAny) {
                result = candidateResult;
                break;
              }
            }
          }
        }
      }

      final resolved = result ??
          LyricsResult(syncedLines: const [], plainLyrics: '');
      if (resolved.hasAny) _cache[key] = resolved;
      return resolved;
    } catch (_) {
      // Leave failures uncached so the user can retry when connectivity returns.
      return LyricsResult(syncedLines: const [], plainLyrics: '');
    } finally {
      client.close();
    }
  }

  LyricsResult _resultFromMap(Map<dynamic, dynamic> item) {
    final syncedRaw = (item['syncedLyrics'] ?? '').toString();
    final plainRaw = (item['plainLyrics'] ?? '').toString();
    return LyricsResult(
      syncedLines: _parseLrc(syncedRaw),
      plainLyrics: plainRaw,
    );
  }

  List<LyricLine> _parseLrc(String lrc) {
    if (lrc.trim().isEmpty) return [];
    final lines = <LyricLine>[];
    final regex = RegExp(r'\\[(\\d{2}):(\\d{2})[.:](\\d{2,3})\\](.*)');

    for (final rawLine in lrc.split('\\n')) {
      final matches = regex.allMatches(rawLine.trim());
      for (final match in matches) {
        final min = int.parse(match.group(1)!);
        final sec = int.parse(match.group(2)!);
        final fraction = match.group(3)!;
        final ms = fraction.length == 2
            ? int.parse(fraction) * 10
            : int.parse(fraction);
        final text = match.group(4)!.trim();
        if (text.isNotEmpty) {
          lines.add(LyricLine(
            timestamp: Duration(minutes: min, seconds: sec, milliseconds: ms),
            text: text,
          ));
        }
      }
    }
    lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return lines;
  }
}
