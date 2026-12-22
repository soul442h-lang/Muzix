import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Small, privacy-conscious in-app log for diagnosing Android media playback.
/// Does not record song titles, artists, URLs, or account information.
class MuzixDiagnostics {
  static Future<File> _file() async {
    final directory = await getTemporaryDirectory();
    return File('${directory.path}/muzix_diagnostics.txt');
  }

  static Future<void> record(String message) async {
    try {
      final file = await _file();
      final line = '${DateTime.now().toIso8601String()} | $message\n';
      if (await file.exists() && await file.length() > 180000) {
        final existing = await file.readAsLines();
        final keep = existing.length > 250
            ? existing.sublist(existing.length - 250)
            : existing;
        await file.writeAsString('${keep.join('\n')}\n', flush: true);
      }
      await file.writeAsString(line, mode: FileMode.append, flush: true);
    } catch (_) {
      // Diagnostics must never interrupt music playback or app startup.
    }
  }

  static Future<File> exportFile() async {
    final file = await _file();
    if (!await file.exists()) {
      await record('DIAGNOSTICS: No events recorded before export');
    }
    return file;
  }
}
