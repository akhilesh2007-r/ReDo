import 'package:material_ui/material_ui.dart';

import '../models/recent_book.dart';
import '../services/library_service.dart';
import '../services/pdf_picker_service.dart';
import '../services/storage_cleanup_service.dart';
import '../theme/app_theme.dart';
import 'reader_screen.dart';
import 'voice_tester_screen.dart';

/// Home/Library screen displaying a prominent button to open a PDF book and
/// the user's locally saved Recent Books list.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final LibraryService _libraryService = LibraryService();
  final PdfPickerService _pickerService = PdfPickerService();
  final StorageCleanupService _cleanupService = StorageCleanupService();

  List<RecentBook> _recentBooks = [];
  bool _isLoading = true;
  bool _isPicking = false;

  @override
  void initState() {
    super.initState();
    _initLibrary();
  }

  Future<void> _initLibrary() async {
    final books = await _libraryService.loadRecentBooks();
    if (mounted) {
      setState(() {
        _recentBooks = books;
        _isLoading = false;
      });
    }
    await _cleanupService.cleanOrphanedFiles(recentBooks: books);
  }

  Future<void> _loadBooks() async {
    final books = await _libraryService.loadRecentBooks();
    if (!mounted) return;
    setState(() {
      _recentBooks = books;
      _isLoading = false;
    });
  }

  Future<void> _pickAndOpenPdf() async {
    if (_isPicking) return;
    setState(() => _isPicking = true);

    try {
      final picked = await _pickerService.pickPdf();
      if (picked == null || !mounted) return;

      final existingIndex = _recentBooks.indexWhere(
        (b) => b.filePath == picked.filePath,
      );
      final book = existingIndex != -1
          ? _recentBooks[existingIndex].copyWith(lastOpenedAt: DateTime.now())
          : RecentBook(
              filePath: picked.filePath,
              title: picked.title,
              lastPage: 1,
              totalPages: 0,
              lastOpenedAt: DateTime.now(),
            );

      await _libraryService.upsertBook(book);
      if (!mounted) return;
      await _openReader(book);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to open PDF: $e')),
      );
    } finally {
      if (mounted) {
        setState(() => _isPicking = false);
      }
    }
  }

  Future<void> _openReader(RecentBook book) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReaderScreen(
          book: book,
          libraryService: _libraryService,
        ),
      ),
    );
    await _loadBooks();
  }

  Future<void> _removeBook(RecentBook book) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: AppColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: AppColors.border),
          ),
          title: const Text(
            'Delete Book?',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          content: Text(
            'Remove "${book.title}" from your library and delete its saved copy from device storage?',
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 14,
              height: 1.4,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text(
                'Cancel',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFEF4444),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );

    if (confirmed != true) return;
    await _libraryService.removeBook(book.filePath);
    await _loadBooks();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Library',
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
      ),
      body: _isLoading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.accent),
            )
          : _recentBooks.isEmpty
              ? _buildEmptyState()
              : _buildLibraryContent(),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const VoiceTesterScreen(),
            ),
          );
        },
        backgroundColor: AppColors.accent,
        foregroundColor: AppColors.onAccent,
        icon: const Icon(Icons.record_voice_over_rounded),
        label: const Text(
          'Voice Tester',
          style: TextStyle(fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: AppColors.surface,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.border),
              ),
              child: const Icon(
                Icons.menu_book_rounded,
                size: 40,
                color: AppColors.accent,
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              'Ready for your next read',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Open a local PDF book to start reading. Your last page is saved automatically.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                height: 1.5,
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 28),
            _buildOpenButton(),
          ],
        ),
      ),
    );
  }

  Widget _buildLibraryContent() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: _buildOpenButton(),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 4, 18, 10),
          child: Text(
            'RECENT BOOKS',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.1,
              color: AppColors.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            itemCount: _recentBooks.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (context, index) {
              final book = _recentBooks[index];
              return _RecentBookCard(
                book: book,
                onTap: () => _openReader(book),
                onRemove: () => _removeBook(book),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildOpenButton() {
    return FilledButton.icon(
      onPressed: _isPicking ? null : _pickAndOpenPdf,
      icon: _isPicking
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.onAccent,
              ),
            )
          : const Icon(Icons.folder_open_rounded),
      label: Text(_isPicking ? 'Opening...' : 'Open PDF Book'),
    );
  }
}

class _RecentBookCard extends StatelessWidget {
  const _RecentBookCard({
    required this.book,
    required this.onTap,
    required this.onRemove,
  });

  final RecentBook book;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final pageSummary = book.totalPages > 0
        ? 'Page ${book.lastPage} of ${book.totalPages}'
        : 'Page ${book.lastPage}';

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 60,
                decoration: BoxDecoration(
                  color: AppColors.surfaceElevated,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.border),
                ),
                child: const Icon(
                  Icons.picture_as_pdf_rounded,
                  color: AppColors.accent,
                  size: 24,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '$pageSummary  •  ${_formatRelativeDate(book.lastOpenedAt)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    if (book.totalPages > 0) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: book.progress,
                          minHeight: 4,
                          backgroundColor: AppColors.surfaceElevated,
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            AppColors.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 6),
              IconButton(
                onPressed: onRemove,
                tooltip: 'Remove from recent',
                icon: const Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatRelativeDate(DateTime date) {
    final diff = DateTime.now().difference(date);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    if (diff.inDays == 1) return 'Yesterday';
    return '${diff.inDays}d ago';
  }
}
