import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:reading_app/main.dart';
import 'package:reading_app/services/pdf_text_service.dart';
import 'package:reading_app/services/tts_text_preprocessor.dart';

void main() {
  testWidgets('Library screen renders empty state', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(const ReadingApp());
    await tester.pumpAndSettle();

    expect(find.text('Library'), findsOneWidget);
    expect(find.text('Open PDF Book'), findsOneWidget);
    expect(find.text('Voice Tester'), findsOneWidget);
  });

  test('PdfTextService normalizes hyphenation and splits sentences', () {
    final service = PdfTextService();
    const sample =
        'Dr. Watson looked out the win-\ndow. The fog was thick! Was anyone there?';

    final sentences = service.splitIntoSentences(sample);

    expect(sentences, [
      'Dr. Watson looked out the window.',
      'The fog was thick!',
      'Was anyone there?',
    ]);
  });

  test('TtsTextPreprocessor converts numbers and ordinals to words', () {
    expect(
      TtsTextPreprocessor.normalizeForSpeech(
        'In Chapter 2, on the 3rd page, pi is 3.14.',
      ),
      'In Chapter two, on the third page, pi is three point one four.',
    );
  });

  test('PdfTextService keeps headings separate with 750ms pause', () {
    final service = PdfTextService();
    const sample =
        'Chapter 2: The Silver Key\nThe clock ticked softly. Shadows grew long.';

    final chunks = service.splitIntoChunks(sample);

    expect(chunks.length, 3);
    expect(chunks[0].text, 'Chapter 2: The Silver Key');
    expect(chunks[0].pauseAfterMs, PdfTextService.headingOrParagraphPauseMs);
    expect(chunks[1].text, 'The clock ticked softly.');
    expect(chunks[1].pauseAfterMs, PdfTextService.sentencePauseMs);
    expect(chunks[2].text, 'Shadows grew long.');
    expect(chunks[2].pauseAfterMs, PdfTextService.headingOrParagraphPauseMs);
  });

  test('PdfTextService merges charRects into per-line bounding boxes', () {
    final service = PdfTextService();
    // "Hello\nworld." -> 12 chars
    const sample = 'Hello\nworld.';
    final charRects = <PdfRect>[
      // Line 1: "Hello" (y top=700, bottom=688)
      const PdfRect(50, 700, 60, 688),
      const PdfRect(60, 700, 70, 688),
      const PdfRect(70, 700, 80, 688),
      const PdfRect(80, 700, 90, 688),
      const PdfRect(90, 700, 100, 688),
      PdfRect.empty, // '\n'
      // Line 2: "world." (y top=680, bottom=668)
      const PdfRect(50, 680, 62, 668),
      const PdfRect(62, 680, 74, 668),
      const PdfRect(74, 680, 86, 668),
      const PdfRect(86, 680, 98, 668),
      const PdfRect(98, 680, 110, 668),
      const PdfRect(110, 680, 115, 668),
    ];

    final chunks = service.splitIntoChunks(sample, charRects: charRects);

    expect(chunks.length, 1);
    expect(chunks.first.text, 'Hello world.');
    expect(chunks.first.bounds.length, 2);
    expect(chunks.first.bounds[0], const PdfRect(50, 700, 100, 688));
    expect(chunks.first.bounds[1], const PdfRect(50, 680, 115, 668));
  });

  test('PdfTextService merges ascenders and words on same line into one box', () {
    final service = PdfTextService();
    const sample = 'The quick fox';
    final charRects = <PdfRect>[
      const PdfRect(50, 706, 58, 694), // T (tall)
      const PdfRect(58, 706, 65, 694), // h (tall)
      const PdfRect(65, 701, 71, 694), // e (short)
      PdfRect.empty, // space
      const PdfRect(75, 701, 81, 690), // q (descender)
      const PdfRect(81, 701, 87, 694), // u
      const PdfRect(87, 704, 90, 694), // i
      const PdfRect(90, 701, 96, 694), // c
      const PdfRect(96, 706, 102, 694), // k
      PdfRect.empty, // space
      const PdfRect(106, 706, 112, 694), // f
      const PdfRect(112, 701, 118, 694), // o
      const PdfRect(118, 701, 124, 694), // x
    ];

    final chunks = service.splitIntoChunks(sample, charRects: charRects);

    expect(chunks.length, 1);
    expect(chunks.first.bounds.length, 1);
    expect(chunks.first.bounds.first, const PdfRect(50, 706, 124, 690));
  });
}
