import 'package:flutter_test/flutter_test.dart';
import 'package:muzix/music_service.dart';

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
}
