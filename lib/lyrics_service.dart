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

  Future<LyricsResult> fetchLyrics(
    String title,
    String artist, {
    Duration? duration,
  }) async {
    final cleanTitle = title
        .replaceAll(RegExp(r'\s*\([^)]*\)'), '')
        .replaceAll(RegExp(r'\s*\[[^]]*\]'), '')
        .trim();
    final primaryArtist = artist.split(',').first.trim();
    final key = '${cleanTitle.toLowerCase()}::${primaryArtist.toLowerCase()}::${duration?.inSeconds ?? 0}';
    if (_cache.containsKey(key)) return _cache[key]!;

    final client = http.Client();
    try {
      final headers = {
        'User-Agent': 'MuzixApp/2.1 (Android)',
        'Accept': 'application/json',
      };
      final exactUri = Uri.https('lrclib.net', '/api/get', {
        'track_name': cleanTitle,
        'artist_name': primaryArtist,
      });
      final exact = await client.get(exactUri, headers: headers)
          .timeout(const Duration(seconds: 8));

      LyricsResult? result;
      if (exact.statusCode == 200) {
        final body = jsonDecode(exact.body);
        if (body is Map) {
          final exactDuration = body['duration'];
          final durationMatches = duration == null ||
              exactDuration is! num ||
              (exactDuration - duration.inSeconds).abs() <= 12;
          if (durationMatches) result = _resultFromMap(body);
        }
      }

      if (result == null || !result.hasSynced) {
        final searchUri = Uri.https('lrclib.net', '/api/search', {
          'track_name': cleanTitle,
          'artist_name': primaryArtist,
        });
        final response = await client.get(searchUri, headers: headers)
            .timeout(const Duration(seconds: 8));

        if (response.statusCode == 200) {
          final decoded = jsonDecode(response.body);
          if (decoded is List) {
            final candidates = decoded.whereType<Map>().toList();
            candidates.sort((a, b) => _score(
              b, cleanTitle, primaryArtist, duration,
            ).compareTo(_score(a, cleanTitle, primaryArtist, duration)));
            for (final candidate in candidates) {
              final candidateDuration = candidate['duration'];
              if (duration != null &&
                  candidateDuration is num &&
                  candidateDuration > 0 &&
                  (candidateDuration - duration.inSeconds).abs() > 12) {
                continue;
              }
              final candidateResult = _resultFromMap(candidate);
              if (candidateResult.hasSynced) {
                result = candidateResult;
                break;
              }
              if ((result == null || !result.hasAny) && candidateResult.hasAny) {
                result = candidateResult;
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
      return LyricsResult(syncedLines: const [], plainLyrics: '');
    } finally {
      client.close();
    }
  }

  int _score(
    Map<dynamic, dynamic> item,
    String title,
    String artist,
    Duration? duration,
  ) {
    final candidateTitle = (item['trackName'] ?? '').toString().toLowerCase().trim();
    final candidateArtist = (item['artistName'] ?? '').toString().toLowerCase().trim();
    var score = 0;
    if (candidateTitle == title.toLowerCase()) score += 8;
    else if (candidateTitle.contains(title.toLowerCase()) ||
        title.toLowerCase().contains(candidateTitle)) score += 3;
    if (candidateArtist == artist.toLowerCase()) score += 6;
    else if (candidateArtist.contains(artist.toLowerCase())) score += 2;
    if ((item['syncedLyrics'] ?? '').toString().trim().isNotEmpty) score += 5;
    if ((item['plainLyrics'] ?? '').toString().trim().isNotEmpty) score += 1;
    final candidateDuration = item['duration'];
    if (duration != null && candidateDuration is num && candidateDuration > 0) {
      final difference = (candidateDuration - duration.inSeconds).abs();
      if (difference <= 2) score += 8;
      else if (difference <= 6) score += 5;
      else if (difference <= 12) score += 1;
      else score -= 8;
    }
    return score;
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
    final timestampPattern = RegExp(r'^\[(\d{2}):(\d{2})[.:](\d{1,3})\]');
    for (final rawLine in lrc.split(RegExp(r'\r?\n'))) {
      var remaining = rawLine.trim();
      final timestamps = <Duration>[];
      while (true) {
        final match = timestampPattern.firstMatch(remaining);
        if (match == null) break;
        final minutes = int.parse(match.group(1)!);
        final seconds = int.parse(match.group(2)!);
        final fraction = match.group(3)!;
        final milliseconds = fraction.length == 1
            ? int.parse(fraction) * 100
            : fraction.length == 2
                ? int.parse(fraction) * 10
                : int.parse(fraction);
        timestamps.add(Duration(
          minutes: minutes,
          seconds: seconds,
          milliseconds: milliseconds,
        ));
        remaining = remaining.substring(match.end);
      }
      final text = remaining.trim();
      if (text.isEmpty) continue;
      for (final timestamp in timestamps) {
        lines.add(LyricLine(timestamp: timestamp, text: text));
      }
    }
    lines.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return lines;
  }
}
