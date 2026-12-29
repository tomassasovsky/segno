import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/library_palette.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/setup_palette.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/stage_palette.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/system_palette.dart';

/// The screens' colours at standard contrast, for a harness that builds its
/// own [ThemeData] instead of taking `AppTheme.neon`.
const standardPalettes = <ThemeExtension<dynamic>>[
  StagePalette.standard,
  SetupPalette.standard,
  SoundBoardPalette.standard,
  LibraryPalette.standard,
  StagePanelPalette.standard,
  ReadoutPalette.standard,
  SystemPalette.standard,
  PedalBoardPalette.standard,
];
