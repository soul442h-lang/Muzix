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
    final cleanTitle = title.split('(').first.split('-').first.trim();
    final primaryArtist = artist.split(',').first.trim();
    final key = '${cleanTitle.toLowerCase()}::${primaryArtist.toLowerCase()}';

    if (_cache.containsKey(key)) return _cache[key]!;

    try {
      final uri = Uri.parse(
        'https://lrclib.net/api/search?track_name=${Uri.encodeComponent(cleanTitle)}&artist_name=${Uri.encodeComponent(primaryArtist)}',
      );
      final res = await http.get(uri, headers: {
        'User-Agent': 'MuzixApp/2.0',
      }).timeout(const Duration(seconds: 7));

      if (res.statusCode == 200) {
        final list = jsonDecode(res.body) as List;
        if (list.isNotEmpty) {
          final best = list.firstWhere(
            (item) =>
                item['syncedLyrics'] != null &&
                item['syncedLyrics'].toString().trim().isNotEmpty,
            orElse: () => list.first,
          );

          final syncedRaw = best['syncedLyrics']?.toString() ?? '';
          final plainRaw = best['plainLyrics']?.toString() ?? '';
          final parsed = _parseLrc(syncedRaw);

          final result = LyricsResult(
            syncedLines: parsed,
            plainLyrics: plainRaw,
          );
          _cache[key] = result;
          return result;
        }
      }
    } catch (_) {}

    // Empty results may be caused by a temporary provider/network failure.
    // Leave them uncached so a later request can retry.
    return LyricsResult(syncedLines: [], plainLyrics: '');
  }

  List<LyricLine> _parseLrc(String lrc) {
    if (lrc.trim().isEmpty) return [];
    final lines = <LyricLine>[];
    final regex = RegExp(r'\[(\d{2}):(\d{2})\.(\d{2,3})\](.*)');

    for (final rawLine in lrc.split('\n')) {
      final match = regex.firstMatch(rawLine.trim());
      if (match != null) {
        final min = int.parse(match.group(1)!);
        final sec = int.parse(match.group(2)!);
        final msStr = match.group(3)!;
        final ms = msStr.length == 2
            ? int.parse(msStr) * 10
            : int.parse(msStr);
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
