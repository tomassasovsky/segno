import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/app_theme.dart';
import 'package:segno/theme/library_palette.dart';
import 'package:segno/theme/pedal_board_palette.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/setup_palette.dart';
import 'package:segno/theme/sound_board_palette.dart';
import 'package:segno/theme/stage_palette.dart';
import 'package:segno/theme/stage_panel_palette.dart';
import 'package:segno/theme/system_palette.dart';

import '../helpers/standard_palettes.dart';

double _contrast(Color a, Color b) {
  final (la, lb) = (a.computeLuminance(), b.computeLuminance());
  final (hi, lo) = la > lb ? (la, lb) : (lb, la);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  const highContrast = <ThemeExtension<dynamic>>[
    StagePalette.highContrast,
    SetupPalette.highContrast,
    SoundBoardPalette.highContrast,
    LibraryPalette.highContrast,
    StagePanelPalette.highContrast,
    ReadoutPalette.highContrast,
    SystemPalette.highContrast,
    PedalBoardPalette.highContrast,
  ];

  group('screen palettes (SEG-250)', () {
    test('every one is in the theme, and High contrast swaps every one', () {
      for (var i = 0; i < standardPalettes.length; i++) {
        final type = standardPalettes[i].type;
        expect(
          AppTheme.neon.extensions[type],
          same(standardPalettes[i]),
          reason: '$type at standard',
        );
        expect(
          AppTheme.highContrast.extensions[type],
          same(highContrast[i]),
          reason: '$type at high contrast',
        );
      }
    });

    test('the readout follows the same setting', () {
      expect(
        AppTheme.readoutFor(highContrast: false).extension<ReadoutPalette>(),
        same(ReadoutPalette.standard),
      );
      expect(
        AppTheme.readoutFor(highContrast: true).extension<ReadoutPalette>(),
        same(ReadoutPalette.highContrast),
      );
    });

    test('grey text clears 7:1 on its ground, and beats standard', () {
      const stage = (StagePalette.standard, StagePalette.highContrast);
      const setup = (SetupPalette.standard, SetupPalette.highContrast);
      final pairs = <String, (Color, Color, Color, Color)>{
        'stage muted': (
          stage.$1.muted,
          stage.$1.ground,
          stage.$2.muted,
          stage.$2.ground,
        ),
        'stage dim': (
          stage.$1.dim,
          stage.$1.ground,
          stage.$2.dim,
          stage.$2.ground,
        ),
        'setup muted': (
          setup.$1.muted,
          setup.$1.block,
          setup.$2.muted,
          setup.$2.block,
        ),
        'setup faint': (
          setup.$1.faint,
          setup.$1.block,
          setup.$2.faint,
          setup.$2.block,
        ),
      };
      for (final MapEntry(key: name, value: (ink, ground, highInk, highGround))
          in pairs.entries) {
        final high = _contrast(highInk, highGround);
        expect(
          high,
          allOf(greaterThanOrEqualTo(7), greaterThan(_contrast(ink, ground))),
          reason: name,
        );
      }
    });

    test('the Sound page draws edges that clear 3:1 at high contrast', () {
      const high = SoundBoardPalette.highContrast;
      expect(_contrast(high.outline, high.card), greaterThanOrEqualTo(3));
      expect(_contrast(high.tileEdge, high.tile), greaterThanOrEqualTo(3));
      expect(SoundBoardPalette.standard.tileEdge.a, 0);
    });

    test('text clears 4.5:1 at high contrast on every ground it is on', () {
      const stage = StagePalette.highContrast;
      const setup = SetupPalette.highContrast;
      const system = SystemPalette.highContrast;
      for (final (name, ink, ground) in [
        ('a delete button', system.onDestructive, system.destructive),
        ('a delete row', system.destructiveInk, system.sheet),
        ('a delete row on the stage sheet', system.destructiveInk, stage.sheet),
        ('an editor caption', stage.faintText, stage.editor),
        ('a sound caption', stage.faintText, stage.detail),
        ('a white key', stage.keyLabel, stage.keyWhite),
        ('a held key', stage.keyLabel, stage.accent),
        ('a count on a chosen source', stage.sliderFill, stage.ink),
        ('a keyboard key that is on', setup.ink, setup.trackFill),
      ]) {
        expect(_contrast(ink, ground), greaterThanOrEqualTo(4.5), reason: name);
      }
    });

    test('control fills and knobs clear 3:1 at high contrast', () {
      const stage = StagePalette.highContrast;
      const setup = SetupPalette.highContrast;
      const system = SystemPalette.highContrast;
      const board = SoundBoardPalette.highContrast;
      for (final (name, fill, ground) in [
        ('a delete button', system.destructive, system.sheet),
        ('a Setup slider', setup.trackFill, setup.track),
        ('its handle', setup.ink, setup.trackFill),
        ('a board slider', stage.sliderFill, stage.tile),
        ('its handle', stage.ink, stage.sliderFill),
        ('an off switch', stage.knobOff, stage.toggleOff),
        ('a drop target', board.sky, board.target),
        ('an editor tile or row edge', stage.tileEdge, stage.sheet),
        ('a wave choice edge', stage.tileEdge, stage.detail),
      ]) {
        expect(_contrast(fill, ground), greaterThanOrEqualTo(3), reason: name);
      }
    });

    test('the roles split for high contrast share one standard colour', () {
      const stage = StagePalette.standard;
      const system = SystemPalette.standard;
      expect(system.destructiveInk, system.destructive);
      expect({stage.keyLabel, stage.faintText, stage.knobOff}, hasLength(1));
      expect(stage.tileEdge, stage.toggleOff);
    });
  });
}
