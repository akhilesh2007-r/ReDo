import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/tts_voice.dart';
import '../services/offline_tts_service.dart';
import '../services/tts_model_service.dart';
import '../theme/app_theme.dart';

/// Dedicated screen to audition the 3 offline voices (Voice I en-IN, Claire,
/// Thomas) across 4 vertical swipeable sample sentences with instant WAV
/// caching.
class VoiceTesterScreen extends StatefulWidget {
  const VoiceTesterScreen({super.key});

  @override
  State<VoiceTesterScreen> createState() => _VoiceTesterScreenState();
}

class _VoiceTesterScreenState extends State<VoiceTesterScreen> {
  static const List<String> _sampleSentences = [
    'Welcome to the Reader app. In Chapter 2, we explore how steady pacing and clear intonation make reading effortless!',
    'Hmm... that is interesting. Wait—did you really expect the old clock to start running backward right before midnight?',
    'In 2026, artificial intelligence and quantum computing are reshaping how scientists solve complex mathematical problems.',
    'Take a deep breath. Read slowly, pause at every comma, and let the rhythm of the story carry you forward.',
  ];
  static const List<double> _testSpeeds = [0.6, 0.75, 0.85, 1.0, 1.25];

  final TtsModelService _modelService = TtsModelService();
  final PageController _sentenceController = PageController();
  late final OfflineTtsService _ttsService;

  final Map<TtsVoiceModelKind, bool> _modelReadyMap = {};
  final Map<String, Uint8List> _memoryCache = {};
  List<TtsVoice> _voices = TtsVoiceCatalog.voices;

  int _sentenceIndex = 0;
  double _speed = 1.0;
  String? _activeVoiceId;
  bool _isSynthesizing = false;
  bool _isPlaying = false;

  TtsVoiceModelKind? _downloadingKind;
  double _downloadProgress = 0.0;
  String _downloadStatus = '';
  int _requestToken = 0;

  @override
  void initState() {
    super.initState();
    _ttsService = OfflineTtsService(modelService: _modelService)
      ..onStateChanged = (state, _) {
        if (!mounted) return;
        setState(() {
          _isPlaying = state == TtsPlaybackState.playing;
          if (state == TtsPlaybackState.idle && !_isSynthesizing) {
            _activeVoiceId = null;
          }
        });
      };
    _refreshModelStatus();
  }

  @override
  void dispose() {
    _requestToken++;
    _sentenceController.dispose();
    unawaited(_ttsService.dispose());
    super.dispose();
  }

  Future<void> _refreshModelStatus() async {
    final resolvedVoiceOne = await OfflineTtsService.queryVoiceOne();
    if (mounted) {
      setState(() {
        _voices = TtsVoiceCatalog.withResolvedVoiceOne(resolvedVoiceOne);
      });
    }
    for (final kind in TtsVoiceModelKind.values) {
      final ready = await _modelService.isModelReady(kind);
      if (!mounted) return;
      setState(() {
        _modelReadyMap[kind] = ready;
      });
    }
  }

  String _cacheKey(String voiceId, double speed, int sentenceIndex) =>
      '${voiceId}_${speed}_s$sentenceIndex';

  Future<File> _getTempCacheFile(String key) async {
    final tempDir = await getTemporaryDirectory();
    final cacheDir = Directory(p.join(tempDir.path, 'voice_tester_cache'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return File(p.join(cacheDir.path, '$key.wav'));
  }

  Future<Uint8List?> _loadCachedWav(String key) async {
    final inMem = _memoryCache[key];
    if (inMem != null) return inMem;

    final file = await _getTempCacheFile(key);
    if (await file.exists()) {
      final bytes = await file.readAsBytes();
      if (bytes.length > 44) {
        _memoryCache[key] = bytes;
        return bytes;
      }
    }
    return null;
  }

  Future<void> _saveCachedWav(String key, Uint8List bytes) async {
    _memoryCache[key] = bytes;
    try {
      final file = await _getTempCacheFile(key);
      await file.writeAsBytes(bytes, flush: false);
    } catch (_) {
      // Memory cache still works if temp write fails.
    }
  }

  Future<void> _handleVoiceTap(TtsVoice voice) async {
    if (_downloadingKind != null) return;

    if (_activeVoiceId == voice.id && (_isPlaying || _isSynthesizing)) {
      _requestToken++;
      await _ttsService.stop();
      if (!mounted) return;
      setState(() {
        _isPlaying = false;
        _isSynthesizing = false;
        _activeVoiceId = null;
      });
      return;
    }

    final modelKind = voice.modelKind;
    if (modelKind != null && !(_modelReadyMap[modelKind] ?? false)) {
      await _downloadAndTestVoice(voice, modelKind);
      return;
    }

    await _playVoiceSample(voice);
  }

  Future<void> _downloadAndTestVoice(
    TtsVoice voice,
    TtsVoiceModelKind kind,
  ) async {
    setState(() {
      _downloadingKind = kind;
      _downloadProgress = 0.0;
      _downloadStatus = 'Downloading ${voice.name}...';
    });

    try {
      await _modelService.downloadAndInstallModel(
        kind,
        onProgress: (progress, status) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = progress;
            _downloadStatus = status;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _modelReadyMap[kind] = true;
        _downloadingKind = null;
      });
      await _playVoiceSample(voice);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloadingKind = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Voice download failed: $e')),
      );
    }
  }

  Future<void> _playVoiceSample(TtsVoice voice) async {
    final token = ++_requestToken;
    final sentence = _sampleSentences[_sentenceIndex];

    if (voice.engineType == TtsEngineType.systemFlutterTts) {
      setState(() {
        _activeVoiceId = voice.id;
        _isSynthesizing = false;
        _isPlaying = true;
      });
      try {
        await _ttsService.speakSystemSample(
          voice: voice,
          text: sentence,
          speed: _speed,
        );
      } catch (e) {
        if (token != _requestToken || !mounted) return;
        setState(() {
          _isPlaying = false;
          _activeVoiceId = null;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('System TTS failed: $e')),
        );
      }
      return;
    }

    final key = _cacheKey(voice.id, _speed, _sentenceIndex);
    setState(() {
      _activeVoiceId = voice.id;
      _isSynthesizing = true;
      _isPlaying = false;
    });

    try {
      var wavBytes = await _loadCachedWav(key);
      if (token != _requestToken || !mounted) return;

      if (wavBytes == null) {
        wavBytes = await _ttsService.synthesizeSample(
          voice: voice,
          text: sentence,
          speed: _speed,
        );
        if (token != _requestToken || !mounted) return;
        await _saveCachedWav(key, wavBytes);
      }

      if (token != _requestToken || !mounted) return;
      setState(() {
        _isSynthesizing = false;
      });
      await _ttsService.playCachedWav(wavBytes);
    } catch (e) {
      if (token != _requestToken || !mounted) return;
      setState(() {
        _isSynthesizing = false;
        _isPlaying = false;
        _activeVoiceId = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not play voice sample: $e')),
      );
    }
  }

  Future<void> _handleSpeedSelected(double newSpeed) async {
    if (_speed == newSpeed) return;
    final currentVoiceId = _activeVoiceId;
    final wasActive = _isPlaying || _isSynthesizing;
    setState(() => _speed = newSpeed);

    if (wasActive && currentVoiceId != null) {
      await _playVoiceSample(
        TtsVoiceCatalog.byId(currentVoiceId, resolvedVoiceOne: _voices.first),
      );
    }
  }

  void _onSentencePageChanged(int index) {
    if (_sentenceIndex == index) return;
    final wasActive = _isPlaying || _isSynthesizing;
    _requestToken++;
    if (wasActive) {
      unawaited(_ttsService.stop());
    }
    setState(() {
      _sentenceIndex = index;
      if (wasActive) {
        _isPlaying = false;
        _isSynthesizing = false;
        _activeVoiceId = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text(
          'Voice Tester',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildSampleSentenceSlider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                const Text(
                  'SPEED',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.1,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: _testSpeeds.map((s) {
                        final selected = s == _speed;
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text('${s}x'),
                            selected: selected,
                            showCheckmark: false,
                            backgroundColor: AppColors.surface,
                            selectedColor: AppColors.accent,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: selected
                                  ? AppColors.onAccent
                                  : AppColors.textPrimary,
                            ),
                            side: BorderSide(
                              color: selected
                                  ? AppColors.accent
                                  : AppColors.border,
                            ),
                            onSelected: (_) => _handleSpeedSelected(s),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_downloadingKind != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _downloadStatus,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.accent,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _downloadProgress,
                      minHeight: 4,
                      backgroundColor: AppColors.surfaceElevated,
                      valueColor: const AlwaysStoppedAnimation<Color>(
                        AppColors.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const Padding(
            padding: EdgeInsets.fromLTRB(18, 16, 18, 10),
            child: Text(
              'TAP A VOICE TO AUDITION',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.1,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              itemCount: _voices.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final voice = _voices[index];
                final kind = voice.modelKind;
                final isReady =
                    kind == null || (_modelReadyMap[kind] ?? false);
                final isActive = _activeVoiceId == voice.id;
                final isDownloadingThis =
                    kind != null && _downloadingKind == kind;
                final isCached = kind != null &&
                    _memoryCache.containsKey(
                      _cacheKey(voice.id, _speed, _sentenceIndex),
                    );

                String trailingLabel;
                if (!isReady) {
                  trailingLabel = 'Get (${kind.sizeLabel})';
                } else if (isActive && _isSynthesizing) {
                  trailingLabel = 'Synthesizing...';
                } else if (isActive && _isPlaying) {
                  trailingLabel = 'Playing';
                } else if (kind == null) {
                  trailingLabel = 'Built-in';
                } else if (isCached) {
                  trailingLabel = 'Instant';
                } else {
                  trailingLabel = 'Tap to play';
                }

                return Card(
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: isActive ? AppColors.accent : AppColors.border,
                      width: isActive ? 1.5 : 1,
                    ),
                  ),
                  color: isActive
                      ? AppColors.surfaceElevated
                      : AppColors.surface,
                  child: InkWell(
                    onTap: _downloadingKind == null
                        ? () => _handleVoiceTap(voice)
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: isActive
                                  ? AppColors.accent
                                  : AppColors.surfaceElevated,
                              shape: BoxShape.circle,
                              border: Border.all(color: AppColors.border),
                            ),
                            child: isActive && _isSynthesizing
                                ? const Center(
                                    child: SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: AppColors.onAccent,
                                      ),
                                    ),
                                  )
                                : Icon(
                                    isActive && _isPlaying
                                        ? Icons.stop_rounded
                                        : (voice.isMale
                                              ? Icons.record_voice_over_rounded
                                              : Icons.spatial_audio_off_rounded),
                                    size: 20,
                                    color: isActive
                                        ? AppColors.onAccent
                                        : AppColors.accent,
                                  ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  voice.name,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  voice.subtitle,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (isDownloadingThis)
                            const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.accent,
                              ),
                            )
                          else
                            Text(
                              trailingLabel,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isActive || !isReady || isCached
                                    ? AppColors.accent
                                    : AppColors.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSampleSentenceSlider() {
    return Container(
      height: 172,
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: PageView.builder(
              controller: _sentenceController,
              scrollDirection: Axis.vertical,
              itemCount: _sampleSentences.length,
              onPageChanged: _onSentencePageChanged,
              itemBuilder: (context, index) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 8, 16),
                    child: SingleChildScrollView(
                      physics: const NeverScrollableScrollPhysics(),
                      child: Text(
                        _sampleSentences[index],
                        style: const TextStyle(
                          fontSize: 19,
                          height: 1.4,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  '${_sentenceIndex + 1}/${_sampleSentences.length}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),
                ...List.generate(_sampleSentences.length, (i) {
                  final active = i == _sentenceIndex;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    margin: const EdgeInsets.symmetric(vertical: 3),
                    width: 6,
                    height: active ? 18 : 6,
                    decoration: BoxDecoration(
                      color: active ? AppColors.accent : AppColors.border,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  );
                }),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
