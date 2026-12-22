/// Normalizes numbers and ordinals into spoken English words so offline TTS
/// engines without built-in text normalization (like VITS) pronounce them
/// clearly instead of skipping digits.
class TtsTextPreprocessor {
  TtsTextPreprocessor._();

  static const List<String> _ones = [
    'zero',
    'one',
    'two',
    'three',
    'four',
    'five',
    'six',
    'seven',
    'eight',
    'nine',
    'ten',
    'eleven',
    'twelve',
    'thirteen',
    'fourteen',
    'fifteen',
    'sixteen',
    'seventeen',
    'eighteen',
    'nineteen',
  ];

  static const List<String> _tens = [
    '',
    '',
    'twenty',
    'thirty',
    'forty',
    'fifty',
    'sixty',
    'seventy',
    'eighty',
    'ninety',
  ];

  static const Map<int, String> _irregularOrdinals = {
    1: 'first',
    2: 'second',
    3: 'third',
    5: 'fifth',
    8: 'eighth',
    9: 'ninth',
    12: 'twelfth',
  };

  /// Converts ordinals (`2nd`), decimals (`3.14`), and integers (`Chapter 2`)
  /// into spoken words.
  static String normalizeForSpeech(String input) {
    if (input.isEmpty) return input;

    // 1. Ordinals like 1st, 2nd, 3rd, 21st
    var text = input.replaceAllMapped(
      RegExp(r'\b(\d+)(st|nd|rd|th)\b', caseSensitive: false),
      (m) {
        final value = int.tryParse(m.group(1)!);
        if (value == null || value > 999999) return m.group(0)!;
        return _ordinalToWords(value);
      },
    );

    // 2. Decimals like 3.14
    text = text.replaceAllMapped(
      RegExp(r'\b(\d+)\.(\d+)\b'),
      (m) {
        final whole = int.tryParse(m.group(1)!);
        final fracDigits = m.group(2)!;
        if (whole == null || whole > 999999) return m.group(0)!;
        final fracSpoken = fracDigits.split('').map((d) {
          final digit = int.parse(d);
          return _ones[digit];
        }).join(' ');
        return '${intToWords(whole)} point $fracSpoken';
      },
    );

    // 3. Standalone integers
    text = text.replaceAllMapped(
      RegExp(r'\b\d+\b'),
      (m) {
        final value = int.tryParse(m.group(0)!);
        if (value == null || value > 999999) return m.group(0)!;
        return intToWords(value);
      },
    );

    return text;
  }

  static String intToWords(int n) {
    if (n < 0) return 'minus ${intToWords(-n)}';
    if (n < 20) return _ones[n];
    if (n < 100) {
      final rem = n % 10;
      return rem == 0 ? _tens[n ~/ 10] : '${_tens[n ~/ 10]} ${_ones[rem]}';
    }
    if (n < 1000) {
      final rem = n % 100;
      return rem == 0
          ? '${_ones[n ~/ 100]} hundred'
          : '${_ones[n ~/ 100]} hundred ${intToWords(rem)}';
    }
    final thousands = n ~/ 1000;
    final rem = n % 1000;
    return rem == 0
        ? '${intToWords(thousands)} thousand'
        : '${intToWords(thousands)} thousand ${intToWords(rem)}';
  }

  static String _ordinalToWords(int n) {
    if (_irregularOrdinals.containsKey(n)) {
      return _irregularOrdinals[n]!;
    }
    if (n < 20) {
      return '${_ones[n]}th';
    }
    if (n < 100) {
      final rem = n % 10;
      if (rem == 0) {
        final base = _tens[n ~/ 10];
        return '${base.substring(0, base.length - 1)}ieth';
      }
      return '${_tens[n ~/ 10]} ${_ordinalToWords(rem)}';
    }
    final words = intToWords(n);
    return '${words}th';
  }
}
