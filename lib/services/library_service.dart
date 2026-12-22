import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/recent_book.dart';

/// Persists recently opened PDF books and their last-read page locally.
class LibraryService {
  static const String _recentBooksKey = 'recent_books_v1';
  static const int _maxRecentBooks = 20;

  Future<List<RecentBook>> loadRecentBooks() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_recentBooksKey);
    if (raw == null || raw.isEmpty) return [];

    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      final books = decoded
          .whereType<Map<String, dynamic>>()
          .map(RecentBook.fromJson)
          .toList()
        ..sort((a, b) => b.lastOpenedAt.compareTo(a.lastOpenedAt));
      return books;
    } catch (_) {
      return [];
    }
  }

  Future<void> upsertBook(RecentBook book) async {
    final books = await loadRecentBooks();
    books.removeWhere((b) => b.filePath == book.filePath);
    books.insert(0, book);

    if (books.length > _maxRecentBooks) {
      books.removeRange(_maxRecentBooks, books.length);
    }
    await _saveBooks(books);
  }

  Future<void> updateReadingProgress(
    String filePath, {
    required int currentPage,
    required int totalPages,
  }) async {
    final books = await loadRecentBooks();
    final index = books.indexWhere((b) => b.filePath == filePath);
    if (index == -1) return;

    final updated = books[index].copyWith(
      lastPage: currentPage,
      totalPages: totalPages > 0 ? totalPages : books[index].totalPages,
      lastOpenedAt: DateTime.now(),
    );
    books.removeAt(index);
    books.insert(0, updated);
    await _saveBooks(books);
  }

  Future<void> removeBook(String filePath) async {
    final books = await loadRecentBooks();
    books.removeWhere((b) => b.filePath == filePath);
    await _saveBooks(books);

    // Delete the actual PDF file copy if it lives inside our app's books folder.
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final booksDirPath = p.join(docsDir.path, 'books');
      if (p.isWithin(booksDirPath, filePath)) {
        final file = File(filePath);
        if (file.existsSync()) {
          file.deleteSync();
        }
      }
    } catch (_) {
      // Ignore cleanup errors.
    }
  }

  Future<void> _saveBooks(List<RecentBook> books) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(books.map((b) => b.toJson()).toList());
    await prefs.setString(_recentBooksKey, encoded);
  }
}
