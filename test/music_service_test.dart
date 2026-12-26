import 'package:flutter_test/flutter_test.dart';
import 'package:muzix/music_service.dart';
import 'package:muzix/official_search_ranker.dart';

void main() {
  group('Song.fromApiJson', () {
    test('parses the older Saavn response shape and selects the best quality', () {
      final song = Song.fromApiJson({
        'id': 'song-1',
        'name': 'Believer',
        'artists': {
          'primary': [
            {'name': 'Imagine Dragons'},
          ],
        },
        'album': {'name': 'Evolve'},
        'image': [
          {'url': 'https://example.com/small.jpg'},
          {'url': 'https://example.com/large.jpg'},
        ],
        'duration': '204',
        'downloadUrl': [
          {'quality': '96kbps', 'url': 'https://example.com/96.m4a'},
          {'quality': '160kbps', 'url': 'https://example.com/160.m4a'},
          {'quality': '320kbps', 'url': 'https://example.com/320.m4a'},
        ],
      });

      expect(song.id, 'song-1');
      expect(song.title, 'Believer');
      expect(song.artist, 'Imagine Dragons');
      expect(song.album, 'Evolve');
      expect(song.imageUrl, 'https://example.com/large.jpg');
      expect(song.streamUrl, 'https://example.com/320.m4a');
      expect(song.getStreamForQuality('160kbps'), 'https://example.com/160.m4a');
    });

    test('accepts the newer response fields and string artwork', () {
      final song = Song.fromApiJson({
        'id': 'song-2',
        'title': 'Test Song',
        'artist': 'Test Artist',
        'album': 'Test Album',
        'thumbnail': 'https://example.com/cover.jpg',
        'duration': 180,
        'downloadUrl': [
          {'quality': '160kbps', 'url': 'https://example.com/audio.m4a'},
        ],
      });

      expect(song.id, 'song-2');
      expect(song.title, 'Test Song');
      expect(song.artist, 'Test Artist');
      expect(song.album, 'Test Album');
      expect(song.imageUrl, 'https://example.com/cover.jpg');
      expect(song.streamUrl, 'https://example.com/audio.m4a');
    });
  });

  group('official artwork ranking signal', () {
    test('uses artwork URL only as a weak secondary signal', () {
      final tracks = [
        const SearchTrackCandidate(
          id: 'plain',
          title: 'Example Song',
          artist: 'Example Artist',
          duration: Duration(seconds: 200),
        ),
        const SearchTrackCandidate(
          id: 'cover',
          title: 'Example Song',
          artist: 'Example Artist',
          duration: Duration(seconds: 200),
          artworkUrl: 'https://cdn.example.com/album-cover-500x500.jpg',
        ),
        const SearchTrackCandidate(
          id: 'compilation',
          title: 'Example Song',
          artist: 'Example Artist',
          duration: Duration(seconds: 200),
          artworkUrl: 'https://cdn.example.com/compilation-playlist-banner.jpg',
        ),
      ];

      final ranked = rankOfficialTracksFirst<SearchTrackCandidate>(
        tracks,
        query: 'Example Song',
        extract: (track) => track,
      );

      expect(ranked.first.id, 'cover');
      expect(ranked.last.id, 'compilation');
      // Missing artwork is retained and is not treated as proof of a cover.
      expect(ranked.map((track) => track.id), contains('plain'));
    });
  });

  group('Song saved artwork metadata', () {
    test('round-trips offline artwork path', () {
      final song = Song(
        id: 'offline-1',
        title: 'Offline Track',
        artist: 'Test Artist',
        album: 'Test Album',
        imageUrl: 'https://example.com/cover.jpg',
        streamUrl: 'https://example.com/audio.m4a',
        localPath: '/music/offline.m4a',
        artworkLocalPath: '/music/offline-artwork.jpg',
      );

      final restored = Song.fromSavedJson(song.toJson());

      expect(restored.localPath, '/music/offline.m4a');
      expect(restored.artworkLocalPath, '/music/offline-artwork.jpg');
    });
  });

  group('deduplicateSearchTracks', () {
    test('removes duplicate IDs and exact title/artist duplicates only', () {
      final tracks = [
        const SearchTrackCandidate(
          id: 'one',
          title: 'Believer',
          artist: 'Imagine Dragons',
        ),
        const SearchTrackCandidate(
          id: 'two',
          title: ' believer ',
          artist: 'IMAGINE DRAGONS',
        ),
        const SearchTrackCandidate(
          id: 'three',
          title: 'Believer (Live)',
          artist: 'Imagine Dragons',
        ),
        const SearchTrackCandidate(
          id: 'four',
          title: 'Believer',
          artist: 'Other Artist',
        ),
        const SearchTrackCandidate(
          id: 'four',
          title: 'Different title',
          artist: 'Another Artist',
        ),
      ];

      final unique = deduplicateSearchTracks<SearchTrackCandidate>(
        tracks,
        extract: (track) => track,
      );

      expect(unique.map((track) => track.id).toList(),
          ['one', 'three', 'four']);
    });
  });
}
