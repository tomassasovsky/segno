import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/stage_palette.dart';

/// The colours the redesign's Library boards draw beyond [StagePalette]
/// (SEG-235: `Library`, `Library: starting a new session`, `Library: backups
/// on a USB drive`). The Library, its New session sheet and the Backups page
/// use these values exactly.
@immutable
class const LibraryPalette({
  /// The header's title of the section that is not shown (`LibAudio`).
  final Color otherTitle = const Color(0xFF6B6B75),

  /// A column heading and the search placeholder.
  final Color label = const Color(0xFF8C8C96),

  /// A row's figures and the LOADED chip's word.
  final Color figure = const Color(0xFFD4D4DA),

  /// The LOADED chip's edge.
  final Color chipEdge = const Color(0xFF5A5A64),

  /// The selected row's fill.
  final Color selectedFill = const Color(0xFF111A22),

  /// The selected row's edge.
  final Color selectedEdge = const Color(0xFF38BDF8),

  /// A track card's edge.
  final Color cardEdge = const Color(0xFF222228),

  /// A track card's well, and the Backups page's section.
  final Color well = const Color(0xFF08080A),

  /// A track card's level.
  final Color level = const Color(0xFF3A3A42),

  /// The New session sheet.
  final Color sheet = const Color(0xFF121216),

  /// The New session sheet's edge.
  final Color sheetEdge = const Color(0xFF2A2A32),

  /// The rules above and below the sheet's toggle row.
  final Color sheetRule = const Color(0xFF22222A),

  /// The page under the New session sheet, dimmed.
  final Color scrim = const Color(0x9E050506),

  /// The sheet's shadow.
  final Color shadow = const Color(0xB2000000),

  /// The page under an audio sheet, dimmed (`LibAudioCopy`).
  final Color audioScrim = const Color(0xB8050506),

  /// An audio sheet's shadow.
  final Color audioShadow = const Color(0x73000000),

  /// An audio recording's waveform (`LibAudio`).
  final Color wave = const Color(0xFF5A5A64),

  /// A refusal or a failure.
  final Color failure = const Color(0xFFFF3B4E),
}) extends ThemeExtension<LibraryPalette> {
  /// The boards' colours.
  static const standard = LibraryPalette();

  /// The same roles at high contrast: lighter text, edges that show, black
  /// grounds and brighter state colours.
  static const highContrast = LibraryPalette(
    otherTitle: Color(0xFFB4B4B4),
    label: Color(0xFFC4C4C8),
    figure: Color(0xFFFFFFFF),
    chipEdge: Color(0xFFA8A8AC),
    selectedEdge: Color(0xFF7DD8FF),
    cardEdge: Color(0xFF6E6E74),
    well: Color(0xFF000000),
    sheet: Color(0xFF0A0A0B),
    sheetEdge: Color(0xFF8A8A90),
    sheetRule: Color(0xFF6E6E74),
    wave: Color(0xFFA8A8AC),
    failure: Color(0xFFFF5470),
  );

  @override
  LibraryPalette copyWith() => this;

  @override
  LibraryPalette lerp(LibraryPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;
}

/// The [LibraryPalette] of a [BuildContext].
extension LibraryPaletteX on BuildContext {
  /// The [LibraryPalette] for this context.
  LibraryPalette get libraryPalette =>
      Theme.of(this).extension<LibraryPalette>()!;
}
