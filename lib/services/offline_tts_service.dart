import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import '../models/tts_voice.dart';
import 'pdf_text_service.dart';
import 'tts_model_service.dart';
import 'tts_text_preprocessor.dart';

enum TtsPlaybackState {
  idle,
  loadingModel,
  synthesizing,
  playing,
  paused,
  error,
}

/// Hybrid offline TTS service supporting:
/// - **Voice I (`en-IN`)** via `flutter_tts` with `awaitSpeakCompletion(true)`.
/// - **Claire (`vits-ljs`)** & **Adam (`kokoro`)** via `sherpa_onnx` in a
///   4-thread worker isolate with 2-chunk lookahead buffering and dual-player
///   cueing.
class OfflineTtsService {
  OfflineTtsService({required this.modelService});

  static const int _lookaheadCount = 2;

  final TtsModelService modelService;
  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<void>? _completeSub;
  final FlutterTts _systemTts = FlutterTts();

  Isolate? _workerIsolate;
  SendPort? _workerSendPort;
  ReceivePort? _workerResponses;

  final Map<int, Completer<Uint8List>> _pendingRequests = {};
  int _nextRequestId = 0;

  List<SpeechChunk> _chunks = const [];
  int _currentSentenceIndex = 0;
  int _currentPageNumber = 1;
  double _speed = 1.0;
  TtsVoice _voice = TtsVoiceCatalog.voiceOne;
  TtsVoiceModelKind? _loadedModelKind;
  int _playbackEpoch = 0;
  int _playSessionId = 0;
  int? _activePlaySessionId;
  int? _activePlayingIndex;

  final Map<int, Future<Uint8List>> _prebufferedAudio = {};
  final Set<int> _readySentenceIndices = {};

  TtsPlaybackState _state = TtsPlaybackState.idle;
  String _statusText = 'Ready';
  bool _audioConfigured = false;
  bool _systemTtsConfigured = false;
  bool _isInitialized = false;
  bool _isDisposed = false;

  void Function(TtsPlaybackState state, String status)? onStateChanged;
  void Function(int sentenceIndex, int totalSentences)? onSentenceChanged;
  VoidCallback? onPageCompleted;

  TtsPlaybackState get state => _state;
  String get statusText => _statusText;
  double get speed => _speed;
  TtsVoice get voice => _voice;
  int get currentSentenceIndex => _currentSentenceIndex;
  int get totalSentences => _chunks.length;
  bool get isInitialized => _isInitialized;

  bool get _isSystemVoice =>
      _voice.engineType == TtsEngineType.systemFlutterTts;

  /// Queries Android's `flutter_tts` engine for installed `en-IN` voices,
  /// logs each voice's `name` and `locale`, and returns Voice I (the first
  /// sorted local `en-IN` voice).
  static Future<TtsVoice> queryVoiceOne() async {
    try {
      final tts = FlutterTts();
      final rawVoices = await tts.getVoices;
      if (rawVoices is! List) return TtsVoiceCatalog.voiceOne;

      final allEnIn = <Map<String, String>>[];
      for (final entry in rawVoices.whereType<Map<dynamic, dynamic>>()) {
        final name = (entry['name'] ?? '').toString();
        final locale = (entry['locale'] ?? '').toString();
        final lowerLocale = locale.toLowerCase();
        if (lowerLocale.contains('en-in') || lowerLocale.contains('en_in')) {
          debugPrint('[TTS] en-IN voice: name=$name, locale=$locale');
          allEnIn.add({'name': name, 'locale': locale});
        }
      }

      if (allEnIn.isEmpty) return TtsVoiceCatalog.voiceOne;

      final localOnly = allEnIn
          .where((v) => !v['name']!.toLowerCase().contains('network'))
          .toList();
      final selected = localOnly.isNotEmpty ? localOnly : allEnIn;
      selected.sort((a, b) => a['name']!.compareTo(b['name']!));

      final first = selected.first;
      return TtsVoice(
        id: TtsVoiceCatalog.defaultVoiceId,
        name: 'Voice I (en-IN)',
        subtitle: 'English (India) • ${first['name']}',
        engineType: TtsEngineType.systemFlutterTts,
        systemVoiceName: first['name'],
        systemLocale: first['locale'] ?? 'en-IN',
        isMale: false,
      );
    } catch (e) {
      debugPrint('[TTS] Failed to query Voice I: $e');
      return TtsVoiceCatalog.voiceOne;
    }
  }

  Future<void> initialize({bool emitReady = true}) async {
    if (_isDisposed) return;

    if (_isSystemVoice) {
      if (_voice.systemVoiceName == null) {
        _voice = await queryVoiceOne();
      }
      await _configureSystemTts();
      _isInitialized = true;
      _loadedModelKind = null;
      if (emitReady) {
        _setState(TtsPlaybackState.idle, 'Ready');
      }
      return;
    }

    final modelKind = _voice.modelKind!;
    if (_isInitialized && _loadedModelKind == modelKind) return;

    _setState(TtsPlaybackState.loadingModel, 'Loading ${_voice.name}...');

    try {
      final paths = await modelService.getInstalledModelPaths(modelKind);
      if (paths == null) {
        _setState(TtsPlaybackState.idle, 'Voice model not downloaded');
        throw StateError('TTS voice model is not downloaded yet.');
      }

      if (!_audioConfigured) {
        await _configureAudioPlayers();
        _audioConfigured = true;
      }

      await _stopWorkerIsolate();
      await _startWorkerIsolate(paths, _voice.engineType);

      _loadedModelKind = modelKind;
      _isInitialized = true;
      if (emitReady) {
        _setState(TtsPlaybackState.idle, 'Ready');
      }
    } catch (e) {
      _isInitialized = false;
      _loadedModelKind = null;
      await _stopWorkerIsolate();
      if (!_isDisposed && _state == TtsPlaybackState.loadingModel) {
        _setState(TtsPlaybackState.error, 'Voice model failed to load');
      }
      rethrow;
    }
  }

  Future<void> _configureSystemTts() async {
    if (_systemTtsConfigured) return;
    _systemTtsConfigured = true;

    await _systemTts.setLanguage(_voice.systemLocale);
    await _systemTts.awaitSpeakCompletion(true);

    _systemTts.setCancelHandler(() {
      debugPrint('[TTS] Utterance cancelled (epoch=$_playbackEpoch)');
    });

    _systemTts.setErrorHandler((msg) {
      debugPrint('[TTS] System TTS error handler: $msg');
      if (!_isDisposed && _isSystemVoice && _state == TtsPlaybackState.playing) {
        _playbackEpoch++;
        _setState(TtsPlaybackState.error, 'TTS error: $msg');
      }
    });
  }

  Future<void> _applySystemVoiceSettings(TtsVoice voice, double speed) async {
    await _configureSystemTts();
    var target = voice;
    if (target.systemVoiceName == null) {
      target = await queryVoiceOne();
      if (_voice.id == target.id) {
        _voice = target;
      }
    }

    await _systemTts.setLanguage(target.systemLocale);
    // Android flutter_tts rate uses 0.5 as normal 1.0x speed.
    final androidRate = (speed * 0.5).clamp(0.25, 1.0);
    await _systemTts.setSpeechRate(androidRate);
    await _systemTts.setPitch(1.0);

    if (target.systemVoiceName != null && target.systemVoiceName!.isNotEmpty) {
      await _systemTts.setVoice({
        'name': target.systemVoiceName!,
        'locale': target.systemLocale,
      });
    }
  }

  Future<void> _configureAudioPlayers() async {
    final context = AudioContext(
      android: const AudioContextAndroid(
        isSpeakerphoneOn: false,
        stayAwake: false,
        contentType: AndroidContentType.speech,
        usageType: AndroidUsageType.media,
        audioFocus: AndroidAudioFocus.gain,
      ),
    );

    await _player.setAudioContext(context);
    await _player.setReleaseMode(ReleaseMode.stop);
    await _completeSub?.cancel();
    _completeSub = _player.onPlayerComplete.listen((_) {
      if (_isSystemVoice) return;
      final completedSession = _activePlaySessionId;
      final completedIndex = _activePlayingIndex;
      if (completedSession == null ||
          completedSession != _playSessionId ||
          completedIndex == null ||
          completedIndex != _currentSentenceIndex) {
        debugPrint(
          '[OfflineTtsService] Ignored stale onPlayerComplete '
          '(completedSession=$completedSession, currentSession=$_playSessionId, '
          'completedIndex=$completedIndex, activeSentenceIndex=$_currentSentenceIndex)',
        );
        return;
      }
      // Invalidate immediately so duplicate completion events cannot double-advance.
      _activePlaySessionId = null;
      _handleSherpaSentenceFinished(completedSession, completedIndex);
    });
  }

  Future<void> _startWorkerIsolate(
    TtsModelPaths paths,
    TtsEngineType engineType,
  ) async {
    final readyPort = ReceivePort();
    _workerResponses = ReceivePort();

    _workerIsolate = await Isolate.spawn(
      _ttsWorkerEntry,
      _WorkerInit(
        mainSendPort: _workerResponses!.sendPort,
        readySendPort: readyPort.sendPort,
        engineType: engineType,
        modelPath: paths.modelPath,
        lexiconPath: paths.lexiconPath,
        tokensPath: paths.tokensPath,
        dataDirPath: paths.dataDirPath ?? '',
      ),
    );

    _workerResponses!.listen((message) {
      if (message is _WorkerResponse) {
        final completer = _pendingRequests.remove(message.id);
        if (completer == null) return;
        if (message.error != null) {
          debugPrint('[OfflineTtsService] Worker error: ${message.error}');
          completer.completeError(StateError(message.error!));
        } else {
          debugPrint(
            '[OfflineTtsService] Synthesized ${message.sampleCount} samples '
            '@ ${message.sampleRate} Hz (${message.wavBytes!.length} bytes)',
          );
          completer.complete(message.wavBytes!);
        }
      }
    });

    final initResult = await readyPort.first;
    readyPort.close();

    if (initResult is SendPort) {
      _workerSendPort = initResult;
    } else if (initResult is String) {
      throw StateError('Failed to initialize Sherpa-ONNX: $initResult');
    } else {
      throw StateError('Unexpected worker initialization result.');
    }
  }

  Future<void> _stopWorkerIsolate() async {
    for (final completer in _pendingRequests.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('TTS worker restarted'));
      }
    }
    _pendingRequests.clear();
    _workerSendPort?.send(null);
    _workerSendPort = null;
    _workerResponses?.close();
    _workerResponses = null;
    _workerIsolate?.kill(priority: Isolate.immediate);
    _workerIsolate = null;
  }

  /// Loads speakable chunks (with natural pause durations) for the active page.
  void loadPageChunks({
    required int pageNumber,
    required List<SpeechChunk> chunks,
    int startIndex = 0,
  }) {
    _playbackEpoch++;
    _playSessionId++;
    _activePlaySessionId = null;
    _activePlayingIndex = null;
    _currentPageNumber = pageNumber;
    _chunks = chunks;
    _currentSentenceIndex = chunks.isEmpty
        ? 0
        : startIndex.clamp(0, chunks.length - 1);
    _clearCache();
    onSentenceChanged?.call(_currentSentenceIndex, _chunks.length);
  }

  /// Loads plain sentences for the active page with default sentence pauses.
  void loadPageSentences({
    required int pageNumber,
    required List<String> sentences,
    int startIndex = 0,
  }) {
    loadPageChunks(
      pageNumber: pageNumber,
      chunks: sentences
          .map(
            (s) => SpeechChunk(
              text: s,
              pauseAfterMs: PdfTextService.sentencePauseMs,
            ),
          )
          .toList(),
      startIndex: startIndex,
    );
  }

  Future<void> togglePlayPause() async {
    if (_state == TtsPlaybackState.playing ||
        _state == TtsPlaybackState.synthesizing) {
      await pause();
    } else if (_state == TtsPlaybackState.paused) {
      await resume();
    } else {
      await startReading();
    }
  }

  Future<void> startReading() async {
    if (_isDisposed) return;
    if (!_isInitialized ||
        (!_isSystemVoice && _loadedModelKind != _voice.modelKind)) {
      await initialize();
    }
    if (_chunks.isEmpty) {
      _setState(
        TtsPlaybackState.idle,
        'No readable text on page $_currentPageNumber',
      );
      return;
    }

    if (_isSystemVoice) {
      await _startSystemSpeakLoop();
    } else {
      await _speakCurrentSherpaSentence();
    }
  }

  Future<void> pause() async {
    _playbackEpoch++;
    _playSessionId++;
    _activePlaySessionId = null;
    if (_isSystemVoice) {
      await _systemTts.stop();
    } else {
      await _player.pause();
    }
    if (!_isDisposed) {
      _setState(
        TtsPlaybackState.paused,
        'Paused • Page $_currentPageNumber',
      );
    }
  }

  Future<void> resume() async {
    if (_chunks.isEmpty) return;
    if (!_isSystemVoice &&
        _player.state == PlayerState.paused &&
        _activePlayingIndex == _currentSentenceIndex) {
      final sessionId = ++_playSessionId;
      _activePlaySessionId = sessionId;
      await _player.resume();
      _setState(
        TtsPlaybackState.playing,
        'Reading page $_currentPageNumber...',
      );
      _scheduleLookahead(_currentSentenceIndex, _playbackEpoch);
    } else if (_isSystemVoice) {
      await _startSystemSpeakLoop();
    } else {
      await _speakCurrentSherpaSentence();
    }
  }

  Future<void> stop() async {
    _playbackEpoch++;
    _playSessionId++;
    _activePlaySessionId = null;
    _activePlayingIndex = null;
    _clearCache();
    await _stopAllAudio();
    if (!_isDisposed) {
      _setState(TtsPlaybackState.idle, 'Ready');
    }
  }

  Future<void> _stopAllAudio() async {
    _activePlaySessionId = null;
    await _player.stop();
    if (_systemTtsConfigured) {
      await _systemTts.stop();
    }
  }

  Future<void> nextSentence() async {
    if (_chunks.isEmpty) return;
    _playbackEpoch++;
    await _stopAllAudio();

    if (_currentSentenceIndex + 1 < _chunks.length) {
      _currentSentenceIndex++;
      onSentenceChanged?.call(_currentSentenceIndex, _chunks.length);
      if (_isSystemVoice) {
        await _startSystemSpeakLoop();
      } else {
        await _speakCurrentSherpaSentence();
      }
    } else {
      if (!_isDisposed) {
        _setState(TtsPlaybackState.idle, 'Finished page $_currentPageNumber');
      }
      onPageCompleted?.call();
    }
  }

  Future<void> previousSentence() async {
    if (_chunks.isEmpty) return;
    _playbackEpoch++;
    await _stopAllAudio();

    if (_currentSentenceIndex > 0) {
      _currentSentenceIndex--;
    }
    onSentenceChanged?.call(_currentSentenceIndex, _chunks.length);
    if (_isSystemVoice) {
      await _startSystemSpeakLoop();
    } else {
      await _speakCurrentSherpaSentence();
    }
  }

  Future<void> setSpeed(double newSpeed) async {
    if (_speed == newSpeed) return;
    _speed = newSpeed;
    _clearCache();
    if (_state == TtsPlaybackState.playing) {
      _playbackEpoch++;
      await _stopAllAudio();
      if (_isSystemVoice) {
        await _startSystemSpeakLoop();
      } else {
        await _speakCurrentSherpaSentence();
      }
    }
  }

  Future<void> setVoice(TtsVoice newVoice) async {
    final modelChanged = newVoice.modelKind != _loadedModelKind ||
        newVoice.engineType != _voice.engineType;
    final voiceChanged = newVoice.id != _voice.id;
    _voice = newVoice;
    if (!voiceChanged && !modelChanged) return;

    final wasPlaying = _state == TtsPlaybackState.playing ||
        _state == TtsPlaybackState.synthesizing;

    _playbackEpoch++;
    _clearCache();
    await _stopAllAudio();

    if (modelChanged) {
      _isInitialized = false;
      _loadedModelKind = null;
      await _stopWorkerIsolate();
      await _player.release();
    }

    if (wasPlaying) {
      await startReading();
    } else if (!_isDisposed) {
      _setState(TtsPlaybackState.idle, 'Ready');
    }
  }

  /// Synthesizes a standalone text sample for Sherpa-ONNX voices (Claire/Adam),
  /// returning WAV bytes suitable for caching and instant playback.
  Future<Uint8List> synthesizeSample({
    required TtsVoice voice,
    required String text,
    required double speed,
  }) async {
    _playbackEpoch++;
    await _stopAllAudio();
    _voice = voice;
    _speed = speed;
    if (!_isInitialized || _loadedModelKind != voice.modelKind) {
      await initialize(emitReady: false);
    }
    return _synthesize(text, speed, voice.speakerId);
  }

  Future<String> _writeActiveWav(Uint8List wavBytes) async {
    final tempDir = await getTemporaryDirectory();
    final file = File(p.join(tempDir.path, 'tts_active.wav'));
    await file.writeAsBytes(wavBytes, flush: true);
    return file.path;
  }

  /// Plays pre-synthesized WAV bytes directly (used by VoiceTesterScreen cache).
  Future<void> playCachedWav(Uint8List wavBytes) async {
    if (_isDisposed) return;
    _playbackEpoch++;
    _playSessionId++;
    _activePlaySessionId = null;
    _activePlayingIndex = null;
    if (!_audioConfigured) {
      await _configureAudioPlayers();
      _audioConfigured = true;
    }
    await _stopAllAudio();
    _setState(TtsPlaybackState.playing, 'Playing sample...');
    try {
      final path = await _writeActiveWav(wavBytes);
      await _player.play(DeviceFileSource(path));
    } on PlatformException catch (e, st) {
      debugPrint(
        '[OfflineTtsService] playCachedWav PlatformException '
        'code=${e.code} message=${e.message} details=${e.details}\n$st',
      );
      _setState(TtsPlaybackState.error, 'TTS error: ${e.message ?? e.code}');
      rethrow;
    }
  }

  /// Speaks a standalone sample via Voice I (`en-IN`) and resets to idle when done.
  Future<void> speakSystemSample({
    required TtsVoice voice,
    required String text,
    required double speed,
  }) async {
    if (_isDisposed) return;
    final epoch = ++_playbackEpoch;
    await _stopAllAudio();
    _voice = voice;
    _speed = speed;
    await _applySystemVoiceSettings(voice, speed);
    if (_isDisposed || epoch != _playbackEpoch) return;

    final normalized = TtsTextPreprocessor.normalizeForSpeech(text);
    _setState(TtsPlaybackState.playing, 'Playing sample...');
    await _systemTts.speak(normalized);

    if (!_isDisposed && epoch == _playbackEpoch) {
      _setState(TtsPlaybackState.idle, 'Ready');
    }
  }

  Future<void> _startSystemSpeakLoop() async {
    if (_isDisposed || _chunks.isEmpty) return;
    final epoch = ++_playbackEpoch;

    await _stopAllAudio();
    if (_isDisposed || epoch != _playbackEpoch) return;

    await _applySystemVoiceSettings(_voice, _speed);
    if (_isDisposed || epoch != _playbackEpoch) return;

    _setState(
      TtsPlaybackState.playing,
      'Reading page $_currentPageNumber...',
    );

    while (!_isDisposed &&
        epoch == _playbackEpoch &&
        _state == TtsPlaybackState.playing &&
        _currentSentenceIndex < _chunks.length) {
      final chunk = _chunks[_currentSentenceIndex];
      onSentenceChanged?.call(_currentSentenceIndex, _chunks.length);

      final normalized = TtsTextPreprocessor.normalizeForSpeech(chunk.text);
      await _systemTts.speak(normalized);

      if (_isDisposed ||
          epoch != _playbackEpoch ||
          _state != TtsPlaybackState.playing) {
        return;
      }

      if (chunk.pauseAfterMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: chunk.pauseAfterMs));
      }

      if (_isDisposed ||
          epoch != _playbackEpoch ||
          _state != TtsPlaybackState.playing) {
        return;
      }

      if (_currentSentenceIndex + 1 < _chunks.length) {
        _currentSentenceIndex++;
      } else {
        _setState(
          TtsPlaybackState.idle,
          'Finished page $_currentPageNumber',
        );
        onPageCompleted?.call();
        return;
      }
    }
  }

  Future<void> _speakCurrentSherpaSentence() async {
    if (_isDisposed || _chunks.isEmpty) return;
    final epoch = ++_playbackEpoch;
    final sessionId = ++_playSessionId;
    final index = _currentSentenceIndex;

    onSentenceChanged?.call(index, _chunks.length);

    final alreadyBuffered = _readySentenceIndices.contains(index);
    if (!alreadyBuffered) {
      _setState(
        TtsPlaybackState.synthesizing,
        'Reading page $_currentPageNumber...',
      );
    }

    try {
      final wavBytes = await _getOrSynthesize(index);
      if (_isDisposed ||
          epoch != _playbackEpoch ||
          sessionId != _playSessionId ||
          index != _currentSentenceIndex) {
        return;
      }

      await _player.stop();
      final path = await _writeActiveWav(wavBytes);
      if (_isDisposed ||
          epoch != _playbackEpoch ||
          sessionId != _playSessionId ||
          index != _currentSentenceIndex) {
        return;
      }

      _activePlayingIndex = index;
      _activePlaySessionId = sessionId;
      debugPrint(
        '[OfflineTtsService] Playing activeSentenceIndex=$index (session=$sessionId)',
      );
      await _player.play(DeviceFileSource(path));

      if (_isDisposed ||
          epoch != _playbackEpoch ||
          sessionId != _playSessionId) {
        return;
      }
      _setState(
        TtsPlaybackState.playing,
        'Reading page $_currentPageNumber...',
      );
      _scheduleLookahead(index, epoch);
    } on PlatformException catch (e, st) {
      _activePlaySessionId = null;
      debugPrint(
        '[OfflineTtsService] Sherpa playback PlatformException '
        'code=${e.code} message=${e.message} details=${e.details}\n$st',
      );
      if (_isDisposed || epoch != _playbackEpoch) return;
      _setState(TtsPlaybackState.error, 'TTS error: ${e.message ?? e.code}');
    } catch (e, st) {
      _activePlaySessionId = null;
      debugPrint('[OfflineTtsService] Sherpa playback error: $e\n$st');
      if (_isDisposed || epoch != _playbackEpoch) return;
      _setState(TtsPlaybackState.error, 'TTS error: $e');
    }
  }

  void _scheduleLookahead(int currentIndex, int epoch) {
    _prebufferedAudio.removeWhere((k, _) => k < currentIndex);
    _readySentenceIndices.removeWhere((k) => k < currentIndex);

    for (var offset = 1; offset <= _lookaheadCount; offset++) {
      final targetIndex = currentIndex + offset;
      if (targetIndex >= _chunks.length) break;
      if (_isDisposed || epoch != _playbackEpoch) break;
      // Pre-synthesize strictly into _prebufferedAudio[targetIndex];
      // never mutate _currentSentenceIndex or trigger highlights here.
      _getOrSynthesize(targetIndex);
    }
  }

  Future<Uint8List> _getOrSynthesize(int index) {
    final existing = _prebufferedAudio[index];
    if (existing != null) return existing;

    late final Future<Uint8List> future;
    future = _synthesize(_chunks[index].text, _speed, _voice.speakerId)
        .then((bytes) {
      _readySentenceIndices.add(index);
      return bytes;
    }).catchError((Object e) {
      if (_prebufferedAudio[index] == future) {
        _prebufferedAudio.remove(index);
        _readySentenceIndices.remove(index);
      }
      throw e;
    });
    _prebufferedAudio[index] = future;
    return future;
  }

  void _clearCache() {
    _prebufferedAudio.clear();
    _readySentenceIndices.clear();
  }

  Future<void> _handleSherpaSentenceFinished(
    int completedSessionId,
    int completedIndex,
  ) async {
    if (_isDisposed ||
        _state != TtsPlaybackState.playing ||
        completedSessionId != _playSessionId ||
        completedIndex != _currentSentenceIndex) {
      return;
    }

    if (_chunks.isEmpty) {
      _setState(TtsPlaybackState.idle, 'Ready');
      return;
    }

    final epoch = _playbackEpoch;
    final pauseMs = _chunks[_currentSentenceIndex].pauseAfterMs;

    if (_currentSentenceIndex + 1 < _chunks.length) {
      if (pauseMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: pauseMs));
      }
      if (_isDisposed ||
          epoch != _playbackEpoch ||
          completedSessionId != _playSessionId ||
          _state != TtsPlaybackState.playing ||
          completedIndex != _currentSentenceIndex) {
        return;
      }
      debugPrint(
        '[OfflineTtsService] Advancing activeSentenceIndex '
        '$_currentSentenceIndex -> ${_currentSentenceIndex + 1}',
      );
      _currentSentenceIndex++;
      await _speakCurrentSherpaSentence();
    } else {
      if (pauseMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: pauseMs));
      }
      if (_isDisposed ||
          epoch != _playbackEpoch ||
          completedSessionId != _playSessionId ||
          _state != TtsPlaybackState.playing) {
        return;
      }
      _setState(
        TtsPlaybackState.idle,
        'Finished page $_currentPageNumber',
      );
      onPageCompleted?.call();
    }
  }

  Future<Uint8List> _synthesize(String text, double speed, int speakerId) {
    final sendPort = _workerSendPort;
    if (sendPort == null) {
      return Future.error(StateError('TTS worker is not initialized'));
    }

    final normalizedText = TtsTextPreprocessor.normalizeForSpeech(text);
    final id = _nextRequestId++;
    final completer = Completer<Uint8List>();
    _pendingRequests[id] = completer;

    sendPort.send(
      _WorkerRequest(
        id: id,
        text: normalizedText,
        speed: speed,
        speakerId: speakerId,
      ),
    );
    return completer.future;
  }

  void _setState(TtsPlaybackState state, String status) {
    _state = state;
    _statusText = status;
    onStateChanged?.call(state, status);
  }

  Future<void> dispose() async {
    _isDisposed = true;
    _playbackEpoch++;
    _playSessionId++;
    _activePlaySessionId = null;
    _clearCache();
    await _completeSub?.cancel();
    _completeSub = null;
    await _stopAllAudio();
    await _player.dispose();
    await _stopWorkerIsolate();
  }
}

class _WorkerInit {
  const _WorkerInit({
    required this.mainSendPort,
    required this.readySendPort,
    required this.engineType,
    required this.modelPath,
    required this.lexiconPath,
    required this.tokensPath,
    required this.dataDirPath,
  });

  final SendPort mainSendPort;
  final SendPort readySendPort;
  final TtsEngineType engineType;
  final String modelPath;
  final String lexiconPath;
  final String tokensPath;
  final String dataDirPath;
}

class _WorkerRequest {
  const _WorkerRequest({
    required this.id,
    required this.text,
    required this.speed,
    required this.speakerId,
  });

  final int id;
  final String text;
  final double speed;
  final int speakerId;
}

class _WorkerResponse {
  const _WorkerResponse({
    required this.id,
    this.wavBytes,
    this.sampleCount = 0,
    this.sampleRate = 0,
    this.error,
  });

  final int id;
  final Uint8List? wavBytes;
  final int sampleCount;
  final int sampleRate;
  final String? error;
}

void _ttsWorkerEntry(_WorkerInit init) {
  sherpa_onnx.OfflineTts? tts;
  try {
    sherpa_onnx.initBindings();
    final modelConfig = sherpa_onnx.OfflineTtsModelConfig(
      vits: sherpa_onnx.OfflineTtsVitsModelConfig(
        model: init.modelPath,
        lexicon: init.lexiconPath,
        tokens: init.tokensPath,
        dataDir: init.dataDirPath,
      ),
      numThreads: 4,
      provider: 'cpu',
    );

    tts = sherpa_onnx.OfflineTts(
      sherpa_onnx.OfflineTtsConfig(
        model: modelConfig,
      ),
    );
  } catch (e) {
    init.readySendPort.send(e.toString());
    return;
  }

  final inbox = ReceivePort();
  init.readySendPort.send(inbox.sendPort);

  inbox.listen((message) {
    if (message == null) {
      tts?.free();
      inbox.close();
      return;
    }
    if (message is _WorkerRequest) {
      try {
        final audio = tts!.generate(
          text: message.text,
          sid: message.speakerId,
          speed: message.speed,
        );
        if (audio.samples.isEmpty || audio.sampleRate <= 0) {
          init.mainSendPort.send(
            _WorkerResponse(
              id: message.id,
              sampleCount: audio.samples.length,
              sampleRate: audio.sampleRate,
              error:
                  'TTS returned empty audio (${audio.samples.length} samples @ ${audio.sampleRate} Hz).',
            ),
          );
          return;
        }
        final trimmed = _trimSilence(audio.samples, audio.sampleRate);
        if (trimmed.isEmpty) {
          init.mainSendPort.send(
            _WorkerResponse(
              id: message.id,
              sampleCount: 0,
              sampleRate: audio.sampleRate,
              error: 'TTS generated only silence (${audio.samples.length} samples).',
            ),
          );
          return;
        }
        final wavBytes = _encodeWav(trimmed, audio.sampleRate);
        init.mainSendPort.send(
          _WorkerResponse(
            id: message.id,
            wavBytes: wavBytes,
            sampleCount: trimmed.length,
            sampleRate: audio.sampleRate,
          ),
        );
      } catch (e) {
        init.mainSendPort.send(
          _WorkerResponse(id: message.id, error: e.toString()),
        );
      }
    }
  });
}

Float32List _trimSilence(Float32List samples, int sampleRate) {
  if (samples.isEmpty || sampleRate <= 0) return samples;
  const threshold = 0.008;
  final marginSamples = (sampleRate * 0.015).round();

  var start = 0;
  while (start < samples.length && samples[start].abs() < threshold) {
    start++;
  }
  if (start >= samples.length) return samples;

  var end = samples.length - 1;
  while (end > start && samples[end].abs() < threshold) {
    end--;
  }

  final safeStart = (start - marginSamples).clamp(0, samples.length);
  final safeEnd = (end + 1 + marginSamples).clamp(safeStart, samples.length);
  return Float32List.sublistView(samples, safeStart, safeEnd);
}

Uint8List _encodeWav(Float32List samples, int sampleRate) {
  const numChannels = 1;
  const bitsPerSample = 16;
  final dataSize = samples.length * 2;
  final byteData = ByteData(44 + dataSize);

  byteData.setUint8(0, 0x52);
  byteData.setUint8(1, 0x49);
  byteData.setUint8(2, 0x46);
  byteData.setUint8(3, 0x46);
  byteData.setUint32(4, 36 + dataSize, Endian.little);
  byteData.setUint8(8, 0x57);
  byteData.setUint8(9, 0x41);
  byteData.setUint8(10, 0x56);
  byteData.setUint8(11, 0x45);

  byteData.setUint8(12, 0x66);
  byteData.setUint8(13, 0x6D);
  byteData.setUint8(14, 0x74);
  byteData.setUint8(15, 0x20);
  byteData.setUint32(16, 16, Endian.little);
  byteData.setUint16(20, 1, Endian.little);
  byteData.setUint16(22, numChannels, Endian.little);
  byteData.setUint32(24, sampleRate, Endian.little);
  byteData.setUint32(
    28,
    sampleRate * numChannels * (bitsPerSample ~/ 8),
    Endian.little,
  );
  byteData.setUint16(32, numChannels * (bitsPerSample ~/ 8), Endian.little);
  byteData.setUint16(34, bitsPerSample, Endian.little);

  byteData.setUint8(36, 0x64);
  byteData.setUint8(37, 0x61);
  byteData.setUint8(38, 0x74);
  byteData.setUint8(39, 0x61);
  byteData.setUint32(40, dataSize, Endian.little);

  for (var i = 0; i < samples.length; i++) {
    final clamped = samples[i].clamp(-1.0, 1.0);
    final pcm = (clamped * 32767.0).round();
    byteData.setInt16(44 + i * 2, pcm, Endian.little);
  }

  return byteData.buffer.asUint8List();
}
