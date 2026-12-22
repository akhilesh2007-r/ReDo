import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../models/recent_book.dart';
import '../models/tts_voice.dart';
import '../services/library_service.dart';
import '../services/offline_tts_service.dart';
import '../services/pdf_text_service.dart';
import '../services/tts_model_service.dart';
import '../services/tts_preferences_service.dart';
import '../theme/app_theme.dart';
import '../widgets/audio_settings_sheet.dart';

/// Displays the original PDF pages visually with smooth vertical scrolling,
/// pinch-to-zoom, automatic reading-progress saving, and hybrid offline TTS
/// (Voice I en-IN, Claire, Adam).
class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    super.key,
    required this.book,
    required this.libraryService,
  });

  final RecentBook book;
  final LibraryService libraryService;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final PdfViewerController _controller = PdfViewerController();
  final PdfTextService _textService = PdfTextService();
  final TtsModelService _modelService = TtsModelService();
  final TtsPreferencesService _prefsService = TtsPreferencesService();
  late final OfflineTtsService _ttsService;

  PdfDocument? _document;
  late int _currentPage;
  late int _totalPages;
  bool _fileExists = true;
  bool _isReady = false;
  Timer? _saveDebounce;

  bool _isModelReady = true;
  bool _isDownloadingModel = false;
  double _downloadProgress = 0.0;
  String _ttsStatus = 'Ready';
  TtsPlaybackState _ttsState = TtsPlaybackState.idle;
  double _speed = 1.0;
  TtsVoice _selectedVoice = TtsVoiceCatalog.voiceOne;
  PdfReadingMode _readingMode = PdfReadingMode.normal;
  int _sentenceIndex = 0;
  int _totalSentences = 0;
  List<SpeechChunk> _pageChunks = const [];
  int? _highlightPage;
  bool _autoScrollEnabled = true;
  bool _isAutoAdvancingPage = false;

  @override
  void initState() {
    super.initState();
    _currentPage = widget.book.lastPage > 0 ? widget.book.lastPage : 1;
    _totalPages = widget.book.totalPages;
    _fileExists = File(widget.book.filePath).existsSync();

    _ttsService = OfflineTtsService(modelService: _modelService)
      ..onStateChanged = _onTtsStateChanged
      ..onSentenceChanged = _onSentenceChanged
      ..onPageCompleted = _onPageCompleted;

    _initTtsPreferences();
  }

  Future<void> _initTtsPreferences() async {
    final savedSpeed = await _prefsService.loadSpeed();
    final savedVoiceId = await _prefsService.loadSelectedVoiceId();
    final savedReadingMode = await _prefsService.loadReadingMode();
    final resolvedVoiceOne = await OfflineTtsService.queryVoiceOne();
    final savedVoice = TtsVoiceCatalog.byId(
      savedVoiceId,
      resolvedVoiceOne: resolvedVoiceOne,
    );
    final kind = savedVoice.modelKind;
    final modelReady =
        kind == null || await _modelService.isModelReady(kind);

    await _ttsService.setSpeed(savedSpeed);
    await _ttsService.setVoice(savedVoice);

    if (!mounted) return;
    setState(() {
      _speed = savedSpeed;
      _selectedVoice = savedVoice;
      _readingMode = savedReadingMode;
      _isModelReady = modelReady;
      _ttsStatus = modelReady ? 'Ready' : 'Tap Play to download AI voice';
    });
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    if (_isReady) {
      unawaited(_persistProgressNow());
    }
    unawaited(_ttsService.dispose());
    super.dispose();
  }

  void _onTtsStateChanged(TtsPlaybackState state, String status) {
    if (!mounted) return;
    setState(() {
      _ttsState = state;
      _ttsStatus = status;
      if (state == TtsPlaybackState.playing ||
          state == TtsPlaybackState.paused ||
          state == TtsPlaybackState.synthesizing) {
        _highlightPage = _currentPage;
      } else {
        _highlightPage = null;
        _autoScrollEnabled = true;
      }
    });
  }

  void _onSentenceChanged(int index, int total) {
    if (!mounted) return;
    setState(() {
      _sentenceIndex = index;
      _totalSentences = total;
    });
    _scrollToActiveSentenceIfNeeded();
  }

  void _onUserManualInteraction() {
    final isReading = _ttsState == TtsPlaybackState.playing ||
        _ttsState == TtsPlaybackState.paused ||
        _ttsState == TtsPlaybackState.synthesizing;
    if (isReading && _autoScrollEnabled) {
      setState(() {
        _autoScrollEnabled = false;
      });
    }
  }

  void _resumeFollowAudio() {
    setState(() {
      _autoScrollEnabled = true;
    });
    _scrollToActiveSentenceIfNeeded(force: true);
  }

  void _scrollToActiveSentenceIfNeeded({bool force = false}) {
    if (!_autoScrollEnabled && !force) return;
    if (!_controller.isReady) return;
    final pageNum = _highlightPage;
    if (pageNum == null ||
        _sentenceIndex < 0 ||
        _sentenceIndex >= _pageChunks.length) {
      return;
    }

    final bounds = _pageChunks[_sentenceIndex].bounds;
    if (bounds.isEmpty) return;

    try {
      final docRect = _controller.calcRectForRectInsidePage(
        pageNumber: pageNum,
        rect: bounds.first,
      );
      final visible = _controller.visibleRect;
      final nearBottomOrBelow =
          docRect.bottom > visible.bottom - visible.height * 0.22;
      final aboveTop = docRect.top < visible.top + 24;

      if (force || nearBottomOrBelow || aboveTop) {
        final targetTop =
            (docRect.top - visible.height * 0.28).clamp(0.0, double.infinity);
        unawaited(
          _controller.goToPosition(
            documentOffset: Offset(visible.left, targetTop),
            duration: const Duration(milliseconds: 350),
          ),
        );
      }
    } catch (_) {
      // Gracefully skip auto-scroll if page layout is not yet measured.
    }
  }

  Future<void> _onPageCompleted() async {
    final doc = _document;
    if (doc == null || !mounted) return;

    var nextPage = _currentPage + 1;
    while (nextPage <= doc.pages.length) {
      final chunks = await _textService.extractChunks(doc, nextPage);
      if (!mounted) return;

      if (chunks.isNotEmpty) {
        _isAutoAdvancingPage = true;
        setState(() {
          _currentPage = nextPage;
          _pageChunks = chunks;
          _highlightPage = nextPage;
        });
        await _controller.goToPage(pageNumber: nextPage);
        _isAutoAdvancingPage = false;
        _persistProgressNow();

        _ttsService.loadPageChunks(
          pageNumber: nextPage,
          chunks: chunks,
        );
        await _ttsService.startReading();
        return;
      }
      nextPage++;
    }

    if (mounted) {
      setState(() {
        _ttsStatus = 'Finished book';
      });
    }
  }

  Future<void> _loadCurrentPageText({bool autoStart = false}) async {
    final doc = _document;
    if (doc == null) return;

    final chunks = await _textService.extractChunks(doc, _currentPage);
    if (!mounted) return;

    setState(() {
      _pageChunks = chunks;
    });
    _ttsService.loadPageChunks(
      pageNumber: _currentPage,
      chunks: chunks,
    );

    if (autoStart) {
      await _ttsService.startReading();
    }
  }

  Future<void> _handlePlayPausePressed() async {
    if (_isDownloadingModel) return;

    if (!_isModelReady) {
      await _downloadModelAndStart();
      return;
    }

    try {
      if ((_ttsState == TtsPlaybackState.idle ||
              _ttsState == TtsPlaybackState.error) &&
          _totalSentences == 0) {
        await _loadCurrentPageText(autoStart: true);
        return;
      }

      await _ttsService.togglePlayPause();
    } catch (e) {
      if (!mounted) return;
      final kind = _selectedVoice.modelKind;
      if (kind != null) {
        await _modelService.deleteInstalledModel(kind);
      }
      if (!mounted) return;
      setState(() {
        _isModelReady = kind == null;
        _ttsState = TtsPlaybackState.error;
        _ttsStatus = kind == null
            ? 'TTS error'
            : 'Voice model failed—tap Play to re-download';
      });
      if (kind != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Voice model failed to load. Re-download?'),
            action: SnackBarAction(
              label: 'Re-download',
              textColor: AppColors.accent,
              onPressed: _downloadModelAndStart,
            ),
          ),
        );
      }
    }
  }

  Future<void> _downloadModelAndStart() async {
    final kind = _selectedVoice.modelKind;
    if (kind == null) return;

    setState(() {
      _isDownloadingModel = true;
      _downloadProgress = 0.0;
      _ttsStatus = 'Downloading ${_selectedVoice.name} voice...';
    });

    try {
      await _modelService.downloadAndInstallModel(
        kind,
        onProgress: (progress, status) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = progress;
            _ttsStatus = status;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _isModelReady = true;
        _isDownloadingModel = false;
      });
      await _loadCurrentPageText(autoStart: true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDownloadingModel = false;
        _ttsStatus = 'Download failed';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not download AI voice model: $e')),
      );
    }
  }

  Future<void> _handleSpeedSelected(double newSpeed) async {
    setState(() => _speed = newSpeed);
    await _prefsService.saveSpeed(newSpeed);
    await _ttsService.setSpeed(newSpeed);
  }

  Future<void> _handleVoiceSelected(TtsVoice newVoice) async {
    setState(() {
      _selectedVoice = newVoice;
      _isModelReady = true;
    });
    await _prefsService.saveSelectedVoiceId(newVoice.id);
    await _ttsService.setVoice(newVoice);
  }

  Future<void> _handleReadingModeChanged(PdfReadingMode mode) async {
    setState(() => _readingMode = mode);
    await _prefsService.saveReadingMode(mode);
  }

  ColorFilter? get _pageColorFilter {
    switch (_readingMode) {
      case PdfReadingMode.normal:
        return null;
      case PdfReadingMode.darkInverted:
        return const ColorFilter.matrix([
          -0.90, 0, 0, 0, 235,
          0, -0.90, 0, 0, 230,
          0, 0, -0.90, 0, 220,
          0, 0, 0, 1, 0,
        ]);
      case PdfReadingMode.warmSepia:
        return const ColorFilter.matrix([
          0.96, 0, 0, 0, 8,
          0, 0.90, 0, 0, 4,
          0, 0, 0.78, 0, 0,
          0, 0, 0, 1, 0,
        ]);
    }
  }

  void _openAudioSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (_) => AudioSettingsSheet(
        currentSpeed: _speed,
        selectedVoice: _selectedVoice,
        readingMode: _readingMode,
        modelService: _modelService,
        onSpeedChanged: _handleSpeedSelected,
        onVoiceSelected: _handleVoiceSelected,
        onReadingModeChanged: _handleReadingModeChanged,
      ),
    );
  }

  Future<void> _persistProgressNow() async {
    await widget.libraryService.updateReadingProgress(
      widget.book.filePath,
      currentPage: _currentPage,
      totalPages: _totalPages,
    );
  }

  void _scheduleProgressSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 400), () {
      _persistProgressNow();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        titleSpacing: 0,
        title: Text(
          widget.book.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: AppColors.textPrimary,
          ),
        ),
        actions: [
          if (_totalPages > 0)
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Text(
                    '$_currentPage / $_totalPages',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: AppColors.accent,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
      body: _fileExists ? _buildPdfViewer() : _buildMissingFileState(),
      bottomNavigationBar: _fileExists ? _buildAudioControlBar() : null,
    );
  }

  Widget _buildPdfViewer() {
    return Stack(
      children: [
        PdfViewer.file(
          widget.book.filePath,
          controller: _controller,
          initialPageNumber: _currentPage,
          params: PdfViewerParams(
            backgroundColor: AppColors.background,
            pageImageColorFilter: _pageColorFilter,
            pageDropShadow: const BoxShadow(
              color: Colors.black54,
              blurRadius: 8,
              offset: Offset(0, 3),
            ),
            onInteractionStart: (_) => _onUserManualInteraction(),
            pageOverlaysBuilder: _buildPageHighlightOverlays,
            onViewerReady: (document, controller) {
              if (!mounted) return;
              setState(() {
                _document = document;
                _isReady = true;
                _totalPages = document.pages.length;
                _currentPage = _currentPage.clamp(1, _totalPages);
              });
              _persistProgressNow();
              unawaited(_loadCurrentPageText());
            },
            onPageChanged: (pageNumber) {
              if (pageNumber == null || !mounted) return;
              if (_isAutoAdvancingPage) return;

              final pageChanged = pageNumber != _currentPage;
              setState(() {
                _currentPage = pageNumber;
              });
              _scheduleProgressSave();

              if (pageChanged) {
                final wasPlaying =
                    _ttsState == TtsPlaybackState.playing ||
                    _ttsState == TtsPlaybackState.synthesizing;
                if (wasPlaying) {
                  unawaited(_ttsService.stop());
                }
                unawaited(_loadCurrentPageText());
              }
            },
            loadingBannerBuilder: (context, bytesDownloaded, totalBytes) {
              return const Center(
                child: CircularProgressIndicator(color: AppColors.accent),
              );
            },
            errorBannerBuilder: (context, error, stackTrace, documentRef) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Could not open PDF.\n$error',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.error),
                  ),
                ),
              );
            },
          ),
        ),
        if (_highlightPage != null && !_autoScrollEnabled)
          Positioned(
            left: 14,
            bottom: 14,
            child: FilledButton.icon(
              onPressed: _resumeFollowAudio,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.surfaceElevated,
                foregroundColor: AppColors.accent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                side: const BorderSide(color: AppColors.accent, width: 1),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                ),
              ),
              icon: const Icon(Icons.my_location_rounded, size: 16),
              label: const Text(
                'Follow Audio',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ),
          ),
        Positioned(
          right: 14,
          bottom: 14,
          child: PopupMenuButton<double>(
            initialValue: _speed,
            color: AppColors.surfaceElevated,
            tooltip: 'Playback speed',
            onSelected: _handleSpeedSelected,
            itemBuilder: (context) => TtsPreferencesService.supportedSpeeds
                .map(
                  (s) => PopupMenuItem<double>(
                    value: s,
                    child: Text(
                      '${s}x',
                      style: TextStyle(
                        color: s == _speed
                            ? AppColors.accent
                            : AppColors.textPrimary,
                        fontWeight: s == _speed
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                )
                .toList(),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 9,
              ),
              decoration: BoxDecoration(
                color: AppColors.surface.withValues(alpha: 0.94),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: AppColors.accent.withValues(alpha: 0.7),
                ),
              ),
              child: Text(
                '${_speed}x',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.accent,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildPageHighlightOverlays(
    BuildContext context,
    Rect pageRect,
    PdfPage page,
  ) {
    if (_highlightPage != page.pageNumber) return const [];
    if (_sentenceIndex < 0 || _sentenceIndex >= _pageChunks.length) {
      return const [];
    }

    final bounds = _pageChunks[_sentenceIndex].bounds;
    if (bounds.isEmpty) return const [];

    final isDarkInverted = _readingMode == PdfReadingMode.darkInverted;

    return bounds.map((pdfRect) {
      final base = pdfRect.toRect(page: page, scaledPageSize: pageRect.size);
      final rect = Rect.fromLTRB(
        base.left - 2.0,
        base.top - 1.5,
        base.right + 2.0,
        base.bottom + 1.5,
      );
      return Positioned.fromRect(
        rect: rect,
        child: IgnorePointer(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            decoration: BoxDecoration(
              color: AppColors.readingHighlight.withValues(
                alpha: isDarkInverted ? 0.25 : 0.22,
              ),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
        ),
      );
    }).toList();
  }

  Widget _buildMissingFileState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.broken_image_outlined,
              size: 48,
              color: AppColors.error,
            ),
            const SizedBox(height: 16),
            const Text(
              'PDF file not found',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'This file may have been moved or removed. Open it again from your library.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Back to Library'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAudioControlBar() {
    final isBusy =
        _ttsState == TtsPlaybackState.loadingModel ||
        _ttsState == TtsPlaybackState.synthesizing ||
        _isDownloadingModel;
    final isPlaying = _ttsState == TtsPlaybackState.playing;
    final canSkip = _isModelReady && !_isDownloadingModel && _totalSentences > 0;

    final subtitle = _totalSentences > 0 &&
            (_ttsState == TtsPlaybackState.playing ||
                _ttsState == TtsPlaybackState.paused ||
                _ttsState == TtsPlaybackState.synthesizing)
        ? '$_ttsStatus  (${_sentenceIndex + 1}/$_totalSentences)'
        : _ttsStatus;

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: const BoxDecoration(
          color: AppColors.surface,
          border: Border(
            top: BorderSide(color: AppColors.border, width: 1),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isDownloadingModel) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _downloadProgress,
                  minHeight: 3,
                  backgroundColor: AppColors.surfaceElevated,
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    AppColors.accent,
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                IconButton(
                  onPressed: canSkip ? _ttsService.previousSentence : null,
                  tooltip: 'Previous sentence',
                  icon: Icon(
                    Icons.skip_previous_rounded,
                    color: canSkip
                        ? AppColors.textPrimary
                        : AppColors.textDisabled,
                  ),
                ),
                Material(
                  color: AppColors.accent,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: _isDownloadingModel ? null : _handlePlayPausePressed,
                    child: SizedBox(
                      width: 42,
                      height: 42,
                      child: Center(
                        child: isBusy && !isPlaying
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.onAccent,
                                ),
                              )
                            : Icon(
                                isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: AppColors.onAccent,
                                size: 26,
                              ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  onPressed: canSkip ? _ttsService.nextSentence : null,
                  tooltip: 'Next sentence',
                  icon: Icon(
                    Icons.skip_next_rounded,
                    color: canSkip
                        ? AppColors.textPrimary
                        : AppColors.textDisabled,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  onPressed: _openAudioSettingsSheet,
                  tooltip: 'Voice & reader settings',
                  iconSize: 22,
                  padding: const EdgeInsets.all(10),
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  icon: const Icon(
                    Icons.tune_rounded,
                    color: AppColors.textPrimary,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
