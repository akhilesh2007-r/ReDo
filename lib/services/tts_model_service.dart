import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/tts_voice.dart';

class TtsModelPaths {
  const TtsModelPaths({
    required this.modelPath,
    required this.lexiconPath,
    required this.tokensPath,
    this.dataDirPath,
  });

  final String modelPath;
  final String lexiconPath;
  final String tokensPath;
  final String? dataDirPath;
}

/// Manages one-time download (with HTTP range-resume and retries) and atomic
/// local extraction of Sherpa-ONNX offline voice models.
class TtsModelService {
  static const String _completeMarkerName = '.complete';
  static const int _maxRetries = 5;
  static const Duration _chunkTimeout = Duration(minutes: 2);

  Future<Directory> _getModelDir(TtsVoiceModelKind kind) async {
    final docsDir = await getApplicationDocumentsDirectory();
    return Directory(p.join(docsDir.path, 'tts_models', kind.folderName));
  }

  /// Returns local model file paths only if the `.complete` marker exists and
  /// all required files pass basic size checks. Any corrupt/incomplete folder
  /// is automatically deleted.
  Future<TtsModelPaths?> getInstalledModelPaths(
    TtsVoiceModelKind kind,
  ) async {
    final dir = await _getModelDir(kind);
    if (!await dir.exists()) return null;

    final marker = File(p.join(dir.path, _completeMarkerName));
    if (!await marker.exists()) {
      await _safeDeleteDir(dir);
      return null;
    }

    final paths = await _findModelFilesInDir(dir, kind);
    if (paths == null) {
      await _safeDeleteDir(dir);
      return null;
    }
    return paths;
  }

  Future<bool> isModelReady(TtsVoiceModelKind kind) async {
    return (await getInstalledModelPaths(kind)) != null;
  }

  Future<void> deleteInstalledModel(TtsVoiceModelKind kind) async {
    final dir = await _getModelDir(kind);
    await _safeDeleteDir(dir);
  }

  /// Downloads (resuming partial bytes across transient drops) and atomically
  /// extracts the requested voice model into app documents storage.
  Future<TtsModelPaths> downloadAndInstallModel(
    TtsVoiceModelKind kind, {
    required void Function(double progress, String status) onProgress,
  }) async {
    final existing = await getInstalledModelPaths(kind);
    if (existing != null) return existing;

    final modelDir = await _getModelDir(kind);
    final parentDir = modelDir.parent;
    if (!await parentDir.exists()) {
      await parentDir.create(recursive: true);
    }

    final partialArchive =
        File(p.join(parentDir.path, '${kind.archiveName}.part'));
    final stagingDir =
        Directory(p.join(parentDir.path, '${kind.folderName}.staging'));

    await _downloadWithResume(
      url: kind.downloadUrl,
      partialFile: partialArchive,
      onProgress: onProgress,
    );

    onProgress(0.88, 'Extracting offline voice model...');
    await _safeDeleteDir(stagingDir);
    await stagingDir.create(recursive: true);

    try {
      final archivePath = partialArchive.path;
      final stagingPath = stagingDir.path;
      await Isolate.run(() => _extractTarBz2(archivePath, stagingPath));

      final extractedPaths = await _findModelFilesInDir(stagingDir, kind);
      if (extractedPaths == null) {
        throw StateError('Voice model files were incomplete after extraction.');
      }

      await File(p.join(stagingDir.path, _completeMarkerName))
          .writeAsString('ok');

      await _safeDeleteDir(modelDir);
      await stagingDir.rename(modelDir.path);
      if (await partialArchive.exists()) {
        await partialArchive.delete();
      }
    } catch (e) {
      await _safeDeleteDir(stagingDir);
      if (await partialArchive.exists()) {
        await partialArchive.delete();
      }
      rethrow;
    }

    onProgress(1.0, 'Voice model ready');
    final paths = await getInstalledModelPaths(kind);
    if (paths == null) {
      throw StateError('Voice model verification failed after installation.');
    }
    return paths;
  }

  Future<void> _downloadWithResume({
    required String url,
    required File partialFile,
    required void Function(double progress, String status) onProgress,
  }) async {
    Object? lastError;

    for (var attempt = 1; attempt <= _maxRetries; attempt++) {
      final client = http.Client();
      try {
        final existingBytes =
            await partialFile.exists() ? await partialFile.length() : 0;

        if (attempt == 1 && existingBytes == 0) {
          onProgress(0.0, 'Connecting to download voice model...');
        } else {
          final mbExisting =
              (existingBytes / (1024 * 1024)).toStringAsFixed(1);
          onProgress(
            existingBytes > 0 ? 0.05 : 0.0,
            'Resuming download from $mbExisting MB (attempt $attempt/$_maxRetries)...',
          );
        }

        final request = http.Request('GET', Uri.parse(url));
        if (existingBytes > 0) {
          request.headers['Range'] = 'bytes=$existingBytes-';
        }

        final response = await client.send(request).timeout(_chunkTimeout);
        debugPrint(
          '[TtsModelService] Download response HTTP ${response.statusCode} '
          '(existingBytes=$existingBytes, contentLength=${response.contentLength})',
        );

        if (response.statusCode == 416 && existingBytes > 0) {
          return;
        }

        if (response.statusCode != 200 && response.statusCode != 206) {
          throw HttpException(
            'Download failed with HTTP ${response.statusCode}',
            uri: Uri.parse(url),
          );
        }

        final isResuming = response.statusCode == 206 && existingBytes > 0;
        final contentLength = response.contentLength ?? 0;
        final totalBytes = contentLength > 0
            ? (isResuming ? existingBytes + contentLength : contentLength)
            : 0;
        var receivedBytes = isResuming ? existingBytes : 0;

        final sink = partialFile.openWrite(
          mode: isResuming ? FileMode.append : FileMode.writeOnly,
        );

        try {
          await for (final chunk in response.stream.timeout(_chunkTimeout)) {
            sink.add(chunk);
            receivedBytes += chunk.length;

            if (totalBytes > 0) {
              final ratio = (receivedBytes / totalBytes).clamp(0.0, 1.0);
              final mbDone = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
              final mbTotal = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
              onProgress(
                ratio * 0.85,
                'Downloading voice ($mbDone / $mbTotal MB)...',
              );
            } else {
              final mbDone = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
              onProgress(0.4, 'Downloading voice ($mbDone MB)...');
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (totalBytes > 0 && receivedBytes < totalBytes) {
          throw const HttpException('Connection closed before download finished');
        }

        return;
      } catch (e, st) {
        debugPrint(
          '[TtsModelService] Download attempt $attempt/$_maxRetries failed: $e\n$st',
        );
        lastError = e;
        if (attempt < _maxRetries) {
          await Future<void>.delayed(Duration(seconds: attempt * 2));
        }
      } finally {
        client.close();
      }
    }

    throw lastError ?? StateError('Voice model download failed');
  }

  Future<TtsModelPaths?> _findModelFilesInDir(
    Directory dir,
    TtsVoiceModelKind kind,
  ) async {
    String? onnxPath;
    String? lexiconPath;
    String? usLexiconPath;
    String? tokensPath;
    String? dataDirPath;

    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is Directory) {
        if (p.basename(entity.path).toLowerCase() == 'espeak-ng-data' &&
            dataDirPath == null) {
          final hasFiles = await entity.list(followLinks: false).isEmpty == false;
          if (hasFiles) {
            dataDirPath = entity.path;
          }
        }
        continue;
      }
      if (entity is! File) continue;
      final name = p.basename(entity.path).toLowerCase();
      if (name.endsWith('.onnx') && onnxPath == null) {
        if (await entity.length() > 5 * 1024 * 1024) {
          onnxPath = entity.path;
        }
      } else if (name == 'lexicon-us-en.txt') {
        if (await entity.length() > 100 * 1024) {
          usLexiconPath = entity.path;
        }
      } else if (name == 'lexicon.txt') {
        if (await entity.length() > 100 * 1024) {
          lexiconPath = entity.path;
        }
      } else if (name == 'tokens.txt') {
        if (await entity.length() > 100) {
          tokensPath = entity.path;
        }
      }
    }

    final resolvedLexicon = usLexiconPath ?? lexiconPath;
    if (onnxPath != null &&
        tokensPath != null &&
        (resolvedLexicon != null || dataDirPath != null)) {
      return TtsModelPaths(
        modelPath: onnxPath,
        lexiconPath: resolvedLexicon ?? '',
        tokensPath: tokensPath,
        dataDirPath: dataDirPath,
      );
    }
    return null;
  }

  Future<void> _safeDeleteDir(Directory dir) async {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // Ignore cleanup errors.
    }
  }
}

void _extractTarBz2(String archivePath, String targetDirPath) {
  final compressed = File(archivePath).readAsBytesSync();
  final tarBytes = BZip2Decoder().decodeBytes(compressed);
  final archive = TarDecoder().decodeBytes(tarBytes);

  for (final file in archive) {
    final outPath = p.normalize(p.join(targetDirPath, file.name));
    if (!p.isWithin(targetDirPath, outPath)) {
      continue;
    }
    if (file.isFile) {
      final outFile = File(outPath);
      outFile.parent.createSync(recursive: true);
      outFile.writeAsBytesSync(file.content as List<int>);
    } else {
      Directory(outPath).createSync(recursive: true);
    }
  }
}

