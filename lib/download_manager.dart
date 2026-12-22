import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class MuzixDownloadItem {
  final String id;
  final String title;
  final String artist;
  final String filePath;
  final String? artworkUrl;

  const MuzixDownloadItem({
    required this.id,
    required this.title,
    required this.artist,
    required this.filePath,
    this.artworkUrl,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'filePath': filePath,
        'artworkUrl': artworkUrl,
      };

  factory MuzixDownloadItem.fromJson(Map<String, dynamic> json) {
    return MuzixDownloadItem(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? 'Unknown Track',
      artist: json['artist']?.toString() ?? 'Unknown Artist',
      filePath: json['filePath']?.toString() ?? '',
      artworkUrl: json['artworkUrl']?.toString(),
    );
  }
}

class MuzixDownloadManager {
  static const String _prefsKey = 'muzix_downloaded_tracks_v1';

  Future<Directory> _downloadsDir() async {
    final baseDir = await getApplicationDocumentsDirectory();
    final dir = Directory('${baseDir.path}/downloads');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<List<MuzixDownloadItem>> loadDownloads() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null || raw.isEmpty) return [];

    List<dynamic> decoded;
    try {
      final value = jsonDecode(raw);
      if (value is! List) return [];
      decoded = value;
    } catch (_) {
      await prefs.remove(_prefsKey);
      return [];
    }
    final validItems = <MuzixDownloadItem>[];

    for (final entry in decoded) {
      if (entry is! Map) continue;
      final item = MuzixDownloadItem.fromJson(Map<String, dynamic>.from(entry));
      if (item.filePath.isNotEmpty && await File(item.filePath).exists()) {
        validItems.add(item);
      }
    }

    if (validItems.length != decoded.length) {
      await _saveDownloads(validItems);
    }
    return validItems;
  }

  Future<void> _saveDownloads(List<MuzixDownloadItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode(items.map((e) => e.toJson()).toList()),
    );
  }

  Future<String> buildTargetFilePath(String trackId, {String ext = 'mp3'}) async {
    final dir = await _downloadsDir();
    final safeId = trackId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return '${dir.path}/$safeId.$ext';
  }

  Future<List<MuzixDownloadItem>> recordDownload(MuzixDownloadItem item) async {
    final current = await loadDownloads();
    current.removeWhere((e) => e.id == item.id || e.filePath == item.filePath);
    current.insert(0, item);
    await _saveDownloads(current);
    return current;
  }

  Future<List<MuzixDownloadItem>> deleteDownload(
    MuzixDownloadItem item, {
    String? currentlyPlayingPath,
    Future<void> Function()? onDeletingActiveTrack,
  }) async {
    if (currentlyPlayingPath != null &&
        currentlyPlayingPath.isNotEmpty &&
        currentlyPlayingPath == item.filePath &&
        onDeletingActiveTrack != null) {
      await onDeletingActiveTrack();
    }

    final file = File(item.filePath);
    if (await file.exists()) {
      await file.delete();
    }

    final remaining = await loadDownloads();
    remaining.removeWhere((e) => e.id == item.id || e.filePath == item.filePath);
    await _saveDownloads(remaining);
    return remaining;
  }
}
