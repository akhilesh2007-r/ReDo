import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class PickedPdf {
  const PickedPdf({required this.filePath, required this.title});

  final String filePath;
  final String title;
}

/// Picks a local PDF via Android's Storage Access Framework and stores a
/// persistent copy in the app's documents directory so Recent Books remain
/// accessible even if system cache is cleared.
class PdfPickerService {
  Future<PickedPdf?> pickPdf() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );

    if (files.isEmpty) return null;

    final picked = files.single;
    final sourcePath = picked.path;
    if (sourcePath == null) return null;

    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) return null;

    final fileName = picked.name.isNotEmpty
        ? picked.name
        : p.basename(sourcePath);
    final title = _stripPdfExtension(fileName);

    final docsDir = await getApplicationDocumentsDirectory();
    final booksDir = Directory(p.join(docsDir.path, 'books'));
    if (!await booksDir.exists()) {
      await booksDir.create(recursive: true);
    }

    final destPath = p.join(booksDir.path, _sanitizeFileName(fileName));
    if (sourcePath != destPath) {
      await sourceFile.copy(destPath);
    }

    return PickedPdf(filePath: destPath, title: title);
  }

  String _stripPdfExtension(String name) {
    if (name.toLowerCase().endsWith('.pdf')) {
      return name.substring(0, name.length - 4);
    }
    return name;
  }

  String _sanitizeFileName(String name) {
    return name.replaceAll(RegExp(r'[^\w\s.\-()]'), '_');
  }
}
