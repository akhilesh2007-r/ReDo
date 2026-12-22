enum TtsEngineType {
  systemFlutterTts,
  sherpaVits,
}

enum TtsVoiceModelKind {
  vitsLjs(
    folderName: 'vits-ljs',
    archiveName: 'vits-ljs.tar.bz2',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-ljs.tar.bz2',
    sizeLabel: '104 MB',
    engineType: TtsEngineType.sherpaVits,
  ),
  vitsVctk(
    folderName: 'vits-vctk',
    archiveName: 'vits-vctk.tar.bz2',
    downloadUrl:
        'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-vctk.tar.bz2',
    sizeLabel: '144 MB',
    engineType: TtsEngineType.sherpaVits,
  );

  const TtsVoiceModelKind({
    required this.folderName,
    required this.archiveName,
    required this.downloadUrl,
    required this.sizeLabel,
    required this.engineType,
  });

  final String folderName;
  final String archiveName;
  final String downloadUrl;
  final String sizeLabel;
  final TtsEngineType engineType;
}

/// Represents a narrator voice profile (Voice I en-IN, Kokoro AI, VITS, or VCTK).
class TtsVoice {
  const TtsVoice({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.engineType,
    this.modelKind,
    this.speakerId = 0,
    this.systemVoiceName,
    this.systemLocale = 'en-IN',
    required this.isMale,
  });

  final String id;
  final String name;
  final String subtitle;
  final TtsEngineType engineType;
  final TtsVoiceModelKind? modelKind;
  final int speakerId;
  final String? systemVoiceName;
  final String systemLocale;
  final bool isMale;
}

class TtsVoiceCatalog {
  TtsVoiceCatalog._();

  static const String defaultVoiceId = 'en_in_voice_1';

  static const TtsVoice voiceOne = TtsVoice(
    id: defaultVoiceId,
    name: 'Voice I (en-IN)',
    subtitle: 'English (India) • Fast Built-in',
    engineType: TtsEngineType.systemFlutterTts,
    systemLocale: 'en-IN',
    isMale: false,
  );

  static const TtsVoice claire = TtsVoice(
    id: 'ljs_female',
    name: 'Claire (VITS)',
    subtitle: 'Female • Warm American Narrator',
    engineType: TtsEngineType.sherpaVits,
    modelKind: TtsVoiceModelKind.vitsLjs,
    speakerId: 0,
    isMale: false,
  );

  static const TtsVoice thomas = TtsVoice(
    id: 'vctk_male_steady',
    name: 'Thomas (VCTK)',
    subtitle: 'Male • Steady Narrator',
    engineType: TtsEngineType.sherpaVits,
    modelKind: TtsVoiceModelKind.vitsVctk,
    speakerId: 2,
    isMale: true,
  );

  static List<TtsVoice> get voices => const [
        voiceOne,
        claire,
        thomas,
      ];

  static List<TtsVoice> withResolvedVoiceOne(TtsVoice resolvedVoiceOne) {
    return [
      resolvedVoiceOne,
      claire,
      thomas,
    ];
  }

  static TtsVoice byId(String id, {TtsVoice? resolvedVoiceOne}) {
    final pool = resolvedVoiceOne != null
        ? withResolvedVoiceOne(resolvedVoiceOne)
        : voices;
    return pool.firstWhere(
      (v) => v.id == id,
      orElse: () => pool.first,
    );
  }
}
