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
