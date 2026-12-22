import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/stage_palette.dart';

/// The colours the redesign's Library boards draw beyond [StagePalette]
/// (SEG-235: `Library`, `Library: starting a new session`, `Library: backups
/// on a USB drive`). The Library, its New session sheet and the Backups page
/// use these values exactly.
abstract final class LibraryPalette {
  /// The header's title of the section that is not shown (`LibAudio`).
  static const Color otherTitle = Color(0xFF6B6B75);

  /// A column heading and the search placeholder.
  static const Color label = Color(0xFF8C8C96);

  /// A row's figures and the LOADED chip's word.
  static const Color figure = Color(0xFFD4D4DA);

  /// The LOADED chip's edge.
  static const Color chipEdge = Color(0xFF5A5A64);

  /// The selected row's fill.
  static const Color selectedFill = Color(0xFF111A22);

  /// The selected row's edge.
  static const Color selectedEdge = Color(0xFF38BDF8);

  /// A track card's edge.
  static const Color cardEdge = Color(0xFF222228);

  /// A track card's well, and the Backups page's section.
  static const Color well = Color(0xFF08080A);

  /// A track card's level.
  static const Color level = Color(0xFF3A3A42);

  /// The New session sheet.
  static const Color sheet = Color(0xFF121216);

  /// The New session sheet's edge.
  static const Color sheetEdge = Color(0xFF2A2A32);

  /// The rules above and below the sheet's toggle row.
  static const Color sheetRule = Color(0xFF22222A);

  /// The page under the New session sheet, dimmed.
  static const Color scrim = Color(0x9E050506);

  /// The sheet's shadow.
  static const Color shadow = Color(0xB2000000);

  /// The page under an audio sheet, dimmed (`LibAudioCopy`).
  static const Color audioScrim = Color(0xB8050506);

  /// An audio sheet's shadow.
  static const Color audioShadow = Color(0x73000000);

  /// An audio recording's waveform (`LibAudio`).
  static const Color wave = Color(0xFF5A5A64);

  /// A refusal or a failure.
  static const Color failure = Color(0xFFFF3B4E);
}
