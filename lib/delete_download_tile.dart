
import 'package:flutter/material.dart';
import 'download_manager.dart';

class DownloadedSongTile extends StatelessWidget {
  final MuzixDownloadItem item;
  final MuzixDownloadManager manager;
  final String? activeAudioPath;
  final VoidCallback onPlay;
  final Future<void> Function()? onStopIfPlaying;
  final void Function(List<MuzixDownloadItem> updatedList) onDeleted;

  const DownloadedSongTile({
    super.key,
    required this.item,
    required this.manager,
    required this.activeAudioPath,
    required this.onPlay,
    required this.onDeleted,
    this.onStopIfPlaying,
  });

  Future<void> _confirmAndDelete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete downloaded song?'),
        content: Text(
          'Remove "${item.title}" from offline storage? You can download it again later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    final updated = await manager.deleteDownload(
      item,
      currentlyPlayingPath: activeAudioPath,
      onDeletingActiveTrack: onStopIfPlaying,
    );

    onDeleted(updated);

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Deleted "${item.title}"')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: onPlay,
      leading: const Icon(Icons.offline_pin),
      title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(item.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: IconButton(
        icon: const Icon(Icons.delete_outline),
        tooltip: 'Delete download',
        onPressed: () => _confirmAndDelete(context),
      ),
    );
  }
}
