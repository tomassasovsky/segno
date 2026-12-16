const _noteNames = [
  'C',
  'C♯',
  'D',
  'D♯',
  'E',
  'F',
  'F♯',
  'G',
  'G♯',
  'A',
  'A♯',
  'B',
];

/// [note]'s name, C3 being 60 (D11).
String noteName(int note) => '${_noteNames[note % 12]}${note ~/ 12 - 2}';
