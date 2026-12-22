import 'dart:math' as math;

import 'package:pdfrx/pdfrx.dart';

/// A speakable text chunk paired with the natural silence duration to pause
/// after it finishes playing and its visual bounding rectangles on the PDF page.
class SpeechChunk {
  const SpeechChunk({
    required this.text,
    required this.pauseAfterMs,
    this.bounds = const [],
  });

  final String text;
  final int pauseAfterMs;
  final List<PdfRect> bounds;
}

class _ParagraphWithIndices {
  const _ParagraphWithIndices({
    required this.text,
    required this.origIndices,
    required this.isHeading,
  });

  final String text;
  final List<int> origIndices;
  final bool isHeading;
}

class _IndexedSegment {
  const _IndexedSegment({
    required this.text,
    required this.start,
    required this.end,
  });

  final String text;
  final int start;
  final int end;
}

/// Extracts readable text from a PDF page and splits it into natural
/// sentences/clauses while preserving headings, paragraph breaks, and
/// line-level bounding boxes for live highlighting.
class PdfTextService {
  static const int _maxChunkChars = 140;
  static const int sentencePauseMs = 380;
  static const int headingOrParagraphPauseMs = 700;
  static const int clausePauseMs = 150;

  /// Extracts speakable chunks with pause metadata and bounding boxes for
  /// 1-indexed [pageNumber].
  Future<List<SpeechChunk>> extractChunks(
    PdfDocument document,
    int pageNumber,
  ) async {
    if (pageNumber < 1 || pageNumber > document.pages.length) {
      return const [];
    }

    final pageText = await document.pages[pageNumber - 1].loadText();
    if (pageText == null) return const [];

    return splitIntoChunks(
      pageText.fullText,
      charRects: pageText.charRects,
    );
  }

  /// Extracts and splits readable sentences for the given 1-indexed [pageNumber].
  Future<List<String>> extractSentences(
    PdfDocument document,
    int pageNumber,
  ) async {
    final chunks = await extractChunks(document, pageNumber);
    return chunks.map((c) => c.text).toList();
  }

  /// Normalizes raw PDF text and splits it into natural speakable strings.
  List<String> splitIntoSentences(String rawText) {
    return splitIntoChunks(rawText).map((c) => c.text).toList();
  }

  /// Normalizes raw PDF text and splits it into [SpeechChunk] items with
  /// deliberate pauses and optional [charRects]-derived line bounding boxes.
  List<SpeechChunk> splitIntoChunks(
    String rawText, {
    List<PdfRect>? charRects,
  }) {
    final paragraphs = _normalizeIntoParagraphs(rawText);
    if (paragraphs.isEmpty) return const [];

    final chunks = <SpeechChunk>[];

    for (final paragraph in paragraphs) {
      final rawParts = _splitParagraph(paragraph.text);

      for (var pIdx = 0; pIdx < rawParts.length; pIdx++) {
        final part = rawParts[pIdx];
        if (part.text.isEmpty) continue;

        final isLastInParagraph = pIdx == rawParts.length - 1;
        final endPause = (paragraph.isHeading || isLastInParagraph)
            ? headingOrParagraphPauseMs
            : sentencePauseMs;

        if (part.text.length <= _maxChunkChars) {
          chunks.add(
            SpeechChunk(
              text: part.text,
              pauseAfterMs: endPause,
              bounds: _computeLineBounds(
                paragraph.origIndices,
                part.start,
                part.end,
                charRects,
              ),
            ),
          );
        } else {
          final subClauses = _splitLongSentence(
            part.text,
            baseOffset: part.start,
          );
          for (var cIdx = 0; cIdx < subClauses.length; cIdx++) {
            final clause = subClauses[cIdx];
            final isLastClause = cIdx == subClauses.length - 1;
            chunks.add(
              SpeechChunk(
                text: clause.text,
                pauseAfterMs: isLastClause ? endPause : clausePauseMs,
                bounds: _computeLineBounds(
                  paragraph.origIndices,
                  clause.start,
                  clause.end,
                  charRects,
                ),
              ),
            );
          }
        }
      }
    }

    return chunks;
  }

  List<_ParagraphWithIndices> _normalizeIntoParagraphs(String raw) {
    final paragraphs = <_ParagraphWithIndices>[];
    final currentChars = <String>[];
    final currentIndices = <int>[];
    var prevEndedWithHyphen = false;

    void flushCurrent() {
      if (currentChars.isEmpty) return;
      final text = currentChars.join();
      final indices = List<int>.from(currentIndices);
      paragraphs.add(
        _ParagraphWithIndices(
          text: text,
          origIndices: indices,
          isHeading: _looksLikeHeading(text),
        ),
      );
      currentChars.clear();
      currentIndices.clear();
      prevEndedWithHyphen = false;
    }

    var i = 0;
    while (i < raw.length) {
      // Find the end of the current raw line.
      var lineEnd = i;
      while (lineEnd < raw.length && raw[lineEnd] != '\n') {
        lineEnd++;
      }

      // Trim trailing \r and whitespace on this line while tracking indices.
      var start = i;
      var end = lineEnd;
      while (start < end && (raw[start] == ' ' || raw[start] == '\t' || raw[start] == '\r')) {
        start++;
      }
      while (end > start && (raw[end - 1] == ' ' || raw[end - 1] == '\t' || raw[end - 1] == '\r')) {
        end--;
      }

      if (start == end) {
        flushCurrent();
        i = lineEnd + 1;
        continue;
      }

      // Check if this line ends with a soft hyphenation across a line break.
      final hasHyphenBreak =
          end > start &&
          raw[end - 1] == '-' &&
          lineEnd + 1 < raw.length &&
          RegExp(r'[a-zA-Z]').hasMatch(raw[lineEnd + 1]);

      final lineChars = <String>[];
      final lineIndices = <int>[];
      var lastWasSpace = false;
      final effectiveEnd = hasHyphenBreak ? end - 1 : end;

      for (var k = start; k < effectiveEnd; k++) {
        final ch = raw[k];
        if (ch == '\r') continue;
        if (ch == ' ' || ch == '\t') {
          if (!lastWasSpace) {
            lineChars.add(' ');
            lineIndices.add(k);
            lastWasSpace = true;
          }
        } else {
          lineChars.add(ch);
          lineIndices.add(k);
          lastWasSpace = false;
        }
      }

      final lineText = lineChars.join();
      final nextChar = lineEnd + 1 < raw.length ? raw[lineEnd + 1] : '';
      final nextStartsLowercase =
          nextChar.isNotEmpty && RegExp(r'[a-z]').hasMatch(nextChar);

      if (currentChars.isEmpty &&
          !hasHyphenBreak &&
          !nextStartsLowercase &&
          _looksLikeHeading(lineText)) {
        flushCurrent();
        paragraphs.add(
          _ParagraphWithIndices(
            text: lineText,
            origIndices: lineIndices,
            isHeading: true,
          ),
        );
      } else {
        if (currentChars.isNotEmpty && !prevEndedWithHyphen) {
          // Insert a single space for the line wrap, mapped to the newline/start.
          currentChars.add(' ');
          currentIndices.add(lineEnd < raw.length ? lineEnd : start);
        }
        currentChars.addAll(lineChars);
        currentIndices.addAll(lineIndices);
        prevEndedWithHyphen = hasHyphenBreak;
      }

      i = lineEnd + 1;
    }

    flushCurrent();
    return paragraphs;
  }

  bool _looksLikeHeading(String line) {
    if (line.length > 75 || line.isEmpty) return false;

    if (RegExp(
      r'^(?:chapter|part|section|book|prologue|epilogue|introduction|preface)\b',
      caseSensitive: false,
    ).hasMatch(line)) {
      return true;
    }

    final endsWithSentencePunct = RegExp(r'[.!?…,;:]$').hasMatch(line);
    if (!endsWithSentencePunct && line.split(' ').length <= 10) {
      return true;
    }

    return false;
  }

  List<_IndexedSegment> _splitParagraph(String paragraph) {
    final result = <_IndexedSegment>[];
    final boundary = RegExp(r'(?<=[.!?…]["”’)\]]*)\s+(?=[A-Z0-9"“‘(\[])');
    var start = 0;

    for (final match in boundary.allMatches(paragraph)) {
      final rawSub = paragraph.substring(start, match.start);
      final trimmed = rawSub.trim();
      if (trimmed.isNotEmpty) {
        final leadingSpaces = rawSub.indexOf(trimmed);
        final segStart = start + leadingSpaces;
        final segEnd = segStart + trimmed.length;

        if (_endsWithAbbreviation(trimmed) && result.isNotEmpty) {
          final prev = result.removeLast();
          result.add(
            _IndexedSegment(
              text: paragraph.substring(prev.start, segEnd).trim(),
              start: prev.start,
              end: segEnd,
            ),
          );
        } else if (_endsWithAbbreviation(trimmed)) {
          continue;
        } else {
          result.add(_IndexedSegment(text: trimmed, start: segStart, end: segEnd));
        }
      }
      start = match.end;
    }

    final rawTail = paragraph.substring(start);
    final tail = rawTail.trim();
    if (tail.isNotEmpty) {
      final leadingSpaces = rawTail.indexOf(tail);
      final segStart = start + leadingSpaces;
      result.add(
        _IndexedSegment(
          text: tail,
          start: segStart,
          end: segStart + tail.length,
        ),
      );
    }

    return result;
  }

  bool _endsWithAbbreviation(String text) {
    return RegExp(
      r'\b(?:Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|vs|etc|e\.g|i\.e)\.$',
      caseSensitive: false,
    ).hasMatch(text);
  }

  List<_IndexedSegment> _splitLongSentence(
    String sentence, {
    required int baseOffset,
  }) {
    final chunks = <_IndexedSegment>[];
    final clauseBoundary = RegExp(r'(?<=[,;:]|—|--)\s+');
    final matches = clauseBoundary.allMatches(sentence).toList();

    final rawClauses = <_IndexedSegment>[];
    var start = 0;
    for (final m in matches) {
      final rawSub = sentence.substring(start, m.start);
      final trimmed = rawSub.trim();
      if (trimmed.isNotEmpty) {
        final lead = rawSub.indexOf(trimmed);
        rawClauses.add(
          _IndexedSegment(
            text: trimmed,
            start: baseOffset + start + lead,
            end: baseOffset + start + lead + trimmed.length,
          ),
        );
      }
      start = m.end;
    }
    final rawTail = sentence.substring(start);
    final tail = rawTail.trim();
    if (tail.isNotEmpty) {
      final lead = rawTail.indexOf(tail);
      rawClauses.add(
        _IndexedSegment(
          text: tail,
          start: baseOffset + start + lead,
          end: baseOffset + start + lead + tail.length,
        ),
      );
    }

    _IndexedSegment? current;
    for (final clause in rawClauses) {
      if (current == null) {
        current = clause;
      } else if (current.text.length + 1 + clause.text.length <= _maxChunkChars) {
        current = _IndexedSegment(
          text: '${current.text} ${clause.text}',
          start: current.start,
          end: clause.end,
        );
      } else {
        chunks.add(current);
        current = clause;
      }
    }
    if (current != null) {
      chunks.add(current);
    }

    return chunks;
  }

  List<PdfRect> _computeLineBounds(
    List<int> origIndices,
    int start,
    int end,
    List<PdfRect>? charRects,
  ) {
    if (charRects == null || charRects.isEmpty) return const [];
    final safeStart = start.clamp(0, origIndices.length);
    final safeEnd = end.clamp(safeStart, origIndices.length);

    final rawRects = <PdfRect>[];
    for (var i = safeStart; i < safeEnd; i++) {
      final origIdx = origIndices[i];
      if (origIdx < 0 || origIdx >= charRects.length) continue;
      final r = charRects[origIdx];
      if (r.isEmpty) continue;
      rawRects.add(r);
    }
    if (rawRects.isEmpty) return const [];

    // Group characters onto visual lines using vertical overlap & centerY
    // tolerance so ascenders/descenders never split a line into word boxes.
    final lines = <PdfRect>[];
    var lineLeft = rawRects.first.left;
    var lineTop = rawRects.first.top;
    var lineRight = rawRects.first.right;
    var lineBottom = rawRects.first.bottom;

    bool isSameVisualLine(
      double aTop,
      double aBottom,
      double bTop,
      double bBottom,
    ) {
      final aCenter = (aTop + aBottom) * 0.5;
      final bCenter = (bTop + bBottom) * 0.5;
      final aHeight = (aTop - aBottom).abs();
      final bHeight = (bTop - bBottom).abs();
      final maxHeight = math.max(8.0, math.max(aHeight, bHeight));

      final overlap = math.min(aTop, bTop) - math.max(aBottom, bBottom);
      if (overlap > 0) return true;
      return (aCenter - bCenter).abs() <= maxHeight * 0.75;
    }

    for (var i = 1; i < rawRects.length; i++) {
      final r = rawRects[i];
      if (isSameVisualLine(lineTop, lineBottom, r.top, r.bottom)) {
        lineLeft = math.min(lineLeft, r.left);
        lineTop = math.max(lineTop, r.top);
        lineRight = math.max(lineRight, r.right);
        lineBottom = math.min(lineBottom, r.bottom);
      } else {
        lines.add(PdfRect(lineLeft, lineTop, lineRight, lineBottom));
        lineLeft = r.left;
        lineTop = r.top;
        lineRight = r.right;
        lineBottom = r.bottom;
      }
    }
    lines.add(PdfRect(lineLeft, lineTop, lineRight, lineBottom));

    // Second pass: merge any adjacent/non-contiguous segments on the same line.
    final mergedLines = <PdfRect>[];
    for (final rect in lines) {
      final matchIdx = mergedLines.indexWhere(
        (existing) => isSameVisualLine(
          existing.top,
          existing.bottom,
          rect.top,
          rect.bottom,
        ),
      );
      if (matchIdx == -1) {
        mergedLines.add(rect);
      } else {
        final existing = mergedLines[matchIdx];
        mergedLines[matchIdx] = PdfRect(
          math.min(existing.left, rect.left),
          math.max(existing.top, rect.top),
          math.max(existing.right, rect.right),
          math.min(existing.bottom, rect.bottom),
        );
      }
    }

    return mergedLines;
  }
}
