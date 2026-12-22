import 'package:material_ui/material_ui.dart';

import '../models/tts_voice.dart';
import '../services/offline_tts_service.dart';
import '../services/storage_cleanup_service.dart';
import '../services/tts_model_service.dart';
import '../services/tts_preferences_service.dart';
import '../theme/app_theme.dart';

/// Modal bottom sheet for selecting playback speed and switching/downloading
/// between Voice I (`en-IN`), Claire (`vits-ljs`), and Thomas (`vits-vctk`).
class AudioSettingsSheet extends StatefulWidget {
  const AudioSettingsSheet({
    super.key,
    required this.currentSpeed,
    required this.selectedVoice,
    required this.readingMode,
    required this.modelService,
    required this.onSpeedChanged,
    required this.onVoiceSelected,
    required this.onReadingModeChanged,
  });

  final double currentSpeed;
  final TtsVoice selectedVoice;
  final PdfReadingMode readingMode;
  final TtsModelService modelService;
  final Future<void> Function(double speed) onSpeedChanged;
  final Future<void> Function(TtsVoice voice) onVoiceSelected;
  final Future<void> Function(PdfReadingMode mode) onReadingModeChanged;

  @override
  State<AudioSettingsSheet> createState() => _AudioSettingsSheetState();
}

class _AudioSettingsSheetState extends State<AudioSettingsSheet> {
  late double _speed;
  late TtsVoice _selectedVoice;
  late PdfReadingMode _readingMode;

  final Map<TtsVoiceModelKind, bool> _modelReadyMap = {};
  final StorageCleanupService _cleanupService = StorageCleanupService();
  List<TtsVoice> _voices = TtsVoiceCatalog.voices;
  StorageAudit? _storageAudit;
  bool _isClearingCache = false;
  TtsVoiceModelKind? _downloadingKind;
  double _downloadProgress = 0.0;
  String _downloadStatus = '';

  @override
  void initState() {
    super.initState();
    _speed = widget.currentSpeed;
    _selectedVoice = widget.selectedVoice;
    _readingMode = widget.readingMode;
    _refreshModelStatus();
  }

  Future<void> _refreshModelStatus() async {
    final resolvedVoiceOne = await OfflineTtsService.queryVoiceOne();
    if (mounted) {
      setState(() {
        _voices = TtsVoiceCatalog.withResolvedVoiceOne(resolvedVoiceOne);
      });
    }
    final audit = await _cleanupService.auditStorage();
    if (mounted) {
      setState(() {
        _storageAudit = audit;
      });
    }
    for (final kind in TtsVoiceModelKind.values) {
      final ready = await widget.modelService.isModelReady(kind);
      if (!mounted) return;
      setState(() {
        _modelReadyMap[kind] = ready;
      });
    }
  }

  Future<void> _handleVoiceTap(TtsVoice voice) async {
    if (_downloadingKind != null) return;

    final kind = voice.modelKind;
    final isReady = kind == null || (_modelReadyMap[kind] ?? false);
    if (isReady) {
      setState(() => _selectedVoice = voice);
      await widget.onVoiceSelected(voice);
      return;
    }

    setState(() {
      _downloadingKind = kind;
      _downloadProgress = 0.0;
      _downloadStatus = 'Starting download...';
    });

    try {
      await widget.modelService.downloadAndInstallModel(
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
        _selectedVoice = voice;
      });
      await widget.onVoiceSelected(voice);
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

  Future<void> _handleClearAudioCache() async {
    if (_isClearingCache) return;
    setState(() => _isClearingCache = true);

    final freed = await _cleanupService.clearAudioCache();
    final updatedAudit = await _cleanupService.auditStorage();
    if (!mounted) return;

    setState(() {
      _isClearingCache = false;
      _storageAudit = updatedAudit;
    });

    final label = freed > 0
        ? 'Cleared ${StorageAudit.formatBytes(freed)} of audio cache'
        : 'Audio cache is already empty';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(label)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxSheetHeight = MediaQuery.of(context).size.height * 0.9;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxSheetHeight),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Audio Settings',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              'PAGE APPEARANCE',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.1,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: PdfReadingMode.values.map((mode) {
                final selected = mode == _readingMode;
                final icon = switch (mode) {
                  PdfReadingMode.normal => Icons.light_mode_rounded,
                  PdfReadingMode.darkInverted => Icons.dark_mode_rounded,
                  PdfReadingMode.warmSepia => Icons.auto_stories_rounded,
                };
                return Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      right: mode == PdfReadingMode.values.last ? 0 : 8,
                    ),
                    child: InkWell(
                      onTap: () async {
                        setState(() => _readingMode = mode);
                        await widget.onReadingModeChanged(mode);
                      },
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: selected
                              ? AppColors.accent
                              : AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: selected
                                ? AppColors.accent
                                : AppColors.border,
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              icon,
                              size: 15,
                              color: selected
                                  ? AppColors.onAccent
                                  : AppColors.textSecondary,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              mode.label,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: selected
                                    ? AppColors.onAccent
                                    : AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 20),
            const Text(
              'PLAYBACK SPEED',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.1,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: TtsPreferencesService.supportedSpeeds.map((s) {
                  final selected = s == _speed;
                  return Padding(
                    padding: EdgeInsets.only(
                      right: s == TtsPreferencesService.supportedSpeeds.last
                          ? 0
                          : 6,
                    ),
                    child: ChoiceChip(
                      label: Text('${s}x'),
                      selected: selected,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                      backgroundColor: AppColors.surfaceElevated,
                      selectedColor: AppColors.accent,
                      labelStyle: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: selected
                            ? AppColors.onAccent
                            : AppColors.textPrimary,
                      ),
                      side: BorderSide(
                        color: selected ? AppColors.accent : AppColors.border,
                      ),
                      onSelected: (_) async {
                        setState(() => _speed = s);
                        await widget.onSpeedChanged(s);
                      },
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'NARRATOR VOICE',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.1,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            if (_downloadingKind != null) ...[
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
              const SizedBox(height: 12),
            ],
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _voices.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final voice = _voices[index];
                final kind = voice.modelKind;
                final isSelected = voice.id == _selectedVoice.id;
                final isReady =
                    kind == null || (_modelReadyMap[kind] ?? false);
                final isDownloadingThis =
                    kind != null && _downloadingKind == kind;

                return InkWell(
                  onTap: _downloadingKind == null
                      ? () => _handleVoiceTap(voice)
                      : null,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? AppColors.surfaceElevated
                          : AppColors.background,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color:
                            isSelected ? AppColors.accent : AppColors.border,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          voice.isMale
                              ? Icons.record_voice_over_rounded
                              : Icons.spatial_audio_off_rounded,
                          size: 20,
                          color: isSelected
                              ? AppColors.accent
                              : AppColors.textSecondary,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                voice.name,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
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
                        if (isSelected && isReady)
                          const Icon(
                            Icons.check_circle_rounded,
                            size: 20,
                            color: AppColors.accent,
                          )
                        else if (isReady)
                          Text(
                            kind == null ? 'Built-in' : 'Ready',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.textSecondary,
                            ),
                          )
                        else if (isDownloadingThis)
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.accent,
                            ),
                          )
                        else
                          Text(
                            'Get (${kind.sizeLabel})',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.accent,
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: 18),
            const Text(
              'STORAGE & CACHE',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.1,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Audio Cache: ${_storageAudit != null ? StorageAudit.formatBytes(_storageAudit!.audioCacheBytes) : "..."}',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Models: ${_storageAudit != null ? StorageAudit.formatBytes(_storageAudit!.modelsBytes) : "..."}  •  Books: ${_storageAudit != null ? StorageAudit.formatBytes(_storageAudit!.booksBytes) : "..."}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _isClearingCache ? null : _handleClearAudioCache,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.accent,
                      side: const BorderSide(color: AppColors.accent),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(
                      _isClearingCache ? 'Clearing...' : 'Clear Audio Cache',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}
