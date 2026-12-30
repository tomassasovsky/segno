/// What an input's name says is plugged into it.
enum InputKind {
  /// A drum machine, a sampler or its pads.
  pads,

  /// A drum or a drum kit's mic.
  drum,

  /// A guitar or a bass.
  guitar,

  /// A synth.
  synth,

  /// A piano, an organ or a keyboard.
  keys,

  /// A voice or a microphone.
  mic,

  /// Nothing the name tells.
  unknown,
}

/// What an input called [name] has plugged in, from the words in it, in
/// English or Spanish.
InputKind inputKindOf(String name) {
  final words = name.toLowerCase();
  bool says(List<String> any) => any.any(words.contains);
  // The drums first: a drum mic is a drum.
  if (says(const ['drum kit', 'pads', 'sampler'])) return InputKind.pads;
  if (says(const ['drum', 'kick', 'snare', 'bater', 'bombo', 'cajón'])) {
    return InputKind.drum;
  }
  if (says(const ['guitar', 'bass', 'bajo', 'gtr'])) return InputKind.guitar;
  if (says(const ['synth', 'sinte'])) return InputKind.synth;
  if (says(const ['piano', 'keys', 'keyboard', 'organ', 'teclado', 'órgano'])) {
    return InputKind.keys;
  }
  if (says(const ['mic', 'voc', 'voz', 'voice', 'vox', 'micr'])) {
    return InputKind.mic;
  }
  return InputKind.unknown;
}
