List<T> deduplicateSearchTracks<T>(
  List<T> items, {
  required SearchTrackCandidate Function(T item) extract,
}) {
  String normalize(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');

  final seenIds = <String>{};
  final seenTrackKeys = <String>{};
  final unique = <T>[];

  for (final item in items) {
    final track = extract(item);
    final id = track.id.trim().toLowerCase();
    final title = normalize(track.title);
    final artist = normalize(track.artist);
    final trackKey = '$title::$artist';

    if (id.isNotEmpty && !seenIds.add(id)) continue;
    if (title.isNotEmpty && artist.isNotEmpty &&
        !seenTrackKeys.add(trackKey)) {
      continue;
    }
    unique.add(item);
  }
  return unique;
}

class SearchTrackCandidate {
  final String id;
  final String title;
  final String artist;
  final String? channelOrLabel;
  final Duration? duration;
  final String? artworkUrl;

  const SearchTrackCandidate({
    required this.id,
    required this.title,
    required this.artist,
    this.channelOrLabel,
    this.duration,
    this.artworkUrl,
  });
}

List<T> rankOfficialTracksFirst<T>(
  List<T> items, {
  required String query,
  required SearchTrackCandidate Function(T item) extract,
}) {
  final cleanedQuery = query.trim().toLowerCase();
  if (cleanedQuery.isEmpty) return List<T>.from(items);

  final queryTokens = cleanedQuery
      .split(RegExp(r'\s+'))
      .where((w) => w.length > 1)
      .toList();

  const variantKeywords = [
    'remix',
    'cover',
    'slowed',
    'reverb',
    'sped up',
    'karaoke',
    'instrumental',
    'live',
    'reaction',
    '8d',
    'nightcore',
    'mashup',
  ];

  final userRequestedVariant = variantKeywords.any(
    (kw) => cleanedQuery.contains(kw),
  );

  int scoreItem(T raw) {
    final track = extract(raw);
    final title = track.title.toLowerCase();
    final artist = track.artist.toLowerCase();
    final channel = (track.channelOrLabel ?? '').toLowerCase();
    final artwork = (track.artworkUrl ?? '').toLowerCase();
    final combined = '$title $artist $channel';

    int score = 0;

    // 1. Official signals
    if (title.contains('official audio') || title.contains('official video')) {
      score += 45;
    } else if (title.contains('official')) {
      score += 25;
    }

    if (channel.contains('official') ||
        channel.contains('vevo') ||
        channel.contains('topic')) {
      score += 30;
    }

    // 2. Query word coverage
    for (final token in queryTokens) {
      if (title.contains(token)) score += 15;
      if (artist.contains(token)) score += 12;
      if (channel.contains(token)) score += 8;
    }

    // 3. Penalize non-official variants unless explicitly searched
    if (!userRequestedVariant) {
      for (final kw in variantKeywords) {
        if (combined.contains(kw)) {
          score -= 35;
        }
      }
    }

    // Artwork is only a secondary clue: prefer standard release-cover
    // assets and avoid obvious compilation/playlist thumbnails. Never reject
    // a track solely because artwork is missing or has an unfamiliar URL.
    if (artwork.isNotEmpty) {
      if (artwork.contains('500x500') || artwork.contains('large') ||
          artwork.contains('album') || artwork.contains('cover')) {
        score += 3;
      }
      if (artwork.contains('playlist') || artwork.contains('compilation') ||
          artwork.contains('mix') || artwork.contains('banner')) {
        score -= 5;
      }
    }

    // 4. Typical song length preference (1.5m to 8m)
    final seconds = track.duration?.inSeconds;
    if (seconds != null) {
      if (seconds >= 90 && seconds <= 480) {
        score += 10;
      } else if (seconds < 45 || seconds > 900) {
        score -= 20;
      }
    }

    return score;
  }

  final indexed = items.asMap().entries.toList();
  indexed.sort((a, b) {
    final diff = scoreItem(b.value).compareTo(scoreItem(a.value));
    if (diff != 0) return diff;
    return a.key.compareTo(b.key);
  });

  return indexed.map((e) => e.value).toList();
}
