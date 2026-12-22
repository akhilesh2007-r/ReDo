import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/recent_book.dart';
import '../models/tts_voice.dart';

class StorageAudit {
  const StorageAudit({
    required this.booksBytes,
    required this.modelsBytes,
    required this.audioCacheBytes,
  });

  final int booksBytes;
  final int modelsBytes;
  final int audioCacheBytes;

  int get totalManagedBytes => booksBytes + modelsBytes + audioCacheBytes;

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

/// Audits app storage folders, removes orphaned PDFs and leftover/incomplete
/// TTS model downloads on startup, and clears temporary TTS audio caches.
class StorageCleanupService {
  Future<Directory> _getBooksDir() async {
    final docsDir = await getApplicationDocumentsDirectory();
    return Directory(p.join(docsDir.path, 'books'));
  }

  Future<Directory> _getModelsDir() async {
    final docsDir = await getApplicationDocumentsDirectory();
    return Directory(p.join(docsDir.path, 'tts_models'));
  }

  Future<Directory> _getVoiceTesterCacheDir() async {
    final tempDir = await getTemporaryDirectory();
    return Directory(p.join(tempDir.path, 'voice_tester_cache'));
  }

  /// Measures and logs the size of `books/`, `tts_models/`, and audio cache.
  Future<StorageAudit> auditStorage() async {
    final booksBytes = await _dirSize(await _getBooksDir());
    final modelsBytes = await _dirSize(await _getModelsDir());
    final audioCacheBytes = await _measureAudioCacheBytes();

    final audit = StorageAudit(
      booksBytes: booksBytes,
      modelsBytes: modelsBytes,
      audioCacheBytes: audioCacheBytes,
    );

    debugPrint(
      '[StorageAudit] books=${StorageAudit.formatBytes(booksBytes)}, '
      'tts_models=${StorageAudit.formatBytes(modelsBytes)}, '
      'audio_cache=${StorageAudit.formatBytes(audioCacheBytes)}, '
      'total=${StorageAudit.formatBytes(audit.totalManagedBytes)}',
    );

    return audit;
  }

  /// Deletes orphaned PDFs not in [recentBooks] and leftover `.staging` /
  /// `.part` / unused model folders inside `tts_models/`.
  Future<void> cleanOrphanedFiles({
    required List<RecentBook> recentBooks,
  }) async {
    final activePaths = recentBooks.map((b) => p.normalize(b.filePath)).toSet();

    // 1. Clean orphaned PDFs in app_flutter/books/
    final booksDir = await _getBooksDir();
    if (booksDir.existsSync()) {
      for (final entity in booksDir.listSync(followLinks: false)) {
        if (entity is File) {
          final normalized = p.normalize(entity.path);
          if (!activePaths.contains(normalized)) {
            try {
              entity.deleteSync();
              debugPrint('[StorageCleanup] Deleted orphan PDF: ${entity.path}');
            } catch (_) {}
          }
        }
      }
    }

    // 2. Clean leftover/incomplete or unused folders/files in tts_models/
    final modelsDir = await _getModelsDir();
    if (modelsDir.existsSync()) {
      final validFolders =
          TtsVoiceModelKind.values.map((k) => k.folderName).toSet();
      for (final entity in modelsDir.listSync(followLinks: false)) {
        final name = p.basename(entity.path);
        if (!validFolders.contains(name)) {
          try {
            entity.deleteSync(recursive: true);
            debugPrint(
              '[StorageCleanup] Deleted leftover model artifact: ${entity.path}',
            );
          } catch (_) {}
        }
      }
    }

    await auditStorage();
  }

  /// Clears temporary TTS audio caches (preserving books & active voice models)
  /// and returns total bytes freed.
  Future<int> clearAudioCache() async {
    var freed = 0;

    final testerCache = await _getVoiceTesterCacheDir();
    if (testerCache.existsSync()) {
      freed += await _dirSize(testerCache);
      try {
        testerCache.deleteSync(recursive: true);
      } catch (_) {}
    }

    final tempDir = await getTemporaryDirectory();
    if (tempDir.existsSync()) {
      for (final entity in tempDir.listSync(followLinks: false)) {
        if (entity is File) {
          final ext = p.extension(entity.path).toLowerCase();
          if (ext == '.wav' || ext == '.mp3') {
            try {
              freed += entity.lengthSync();
              entity.deleteSync();
            } catch (_) {}
          }
        }
      }
    }

    debugPrint(
      '[StorageCleanup] Cleared audio cache: ${StorageAudit.formatBytes(freed)} freed',
    );
    return freed;
  }

  Future<int> _measureAudioCacheBytes() async {
    var total = await _dirSize(await _getVoiceTesterCacheDir());
    final tempDir = await getTemporaryDirectory();
    if (tempDir.existsSync()) {
      for (final entity in tempDir.listSync(followLinks: false)) {
        if (entity is File) {
          final ext = p.extension(entity.path).toLowerCase();
          if (ext == '.wav' || ext == '.mp3') {
            try {
              total += entity.lengthSync();
            } catch (_) {}
          }
        }
      }
    }
    return total;
  }

  Future<int> _dirSize(Directory dir) async {
    if (!dir.existsSync()) return 0;
    var total = 0;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }
}
