import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/view/pedal_setup/external_pedal_art.dart';

import '../helpers/helpers.dart';

/// Where the switches and their indicators are is MEASURED, not drawn: the
/// design study holds the centres in the source raster's own coordinates and
/// the app keeps a copy of them beside the artwork. A hand copy is exactly the
/// kind of thing that drifts, so these checks compare the two.
///
/// The study lives in tomassasovsky/segno-design. These checks read it from
/// the clone next to the main checkout ([segnoDesignDir]) and skip only when
/// there is no clone; a clone without the study fails them. CI's `design` job
/// clones it and runs them.
void main() {
  final design = segnoDesignDir;
  final study = '${design.path}/docs/design/external-switch-study.js';
  final studySkip = design.existsSync()
      ? false
      : 'needs tomassasovsky/segno-design cloned at ${design.path}';

  /// The study's `artwork` object, as {name: {width, height, switches, leds}}.
  Map<String, Map<String, Object>> studyArtwork() {
    final js = File(study).readAsStringSync();
    final line = RegExp(r'const artwork=\{(.+?)\};').firstMatch(js);
    expect(line, isNotNull, reason: '$study no longer declares `artwork`');
    final body = line!.group(1)!;
    final entries = <String, Map<String, Object>>{};
    for (final match in RegExp(
      r'(\w+):\{width:(\d+),height:(\d+),'
      r'switches:\[(.*?)\],leds:\[(.*?)\]\}',
    ).allMatches(body)) {
      List<Offset> points(String raw) => [
        for (final pair in RegExp(r'\[([\d.]+),([\d.]+)\]').allMatches(raw))
          Offset(double.parse(pair.group(1)!), double.parse(pair.group(2)!)),
      ];
      entries[match.group(1)!] = {
        'size': Size(
          double.parse(match.group(2)!),
          double.parse(match.group(3)!),
        ),
        'switches': points(match.group(4)!),
        'leds': points(match.group(5)!),
      };
    }
    return entries;
  }

  test('the study and the app measure the same pedals', () {
    final measured = studyArtwork();
    expect(measured.keys.toSet(), {
      'single',
      'dual',
    }, reason: 'a pedal added to the study needs one here too');
  }, skip: studySkip);

  test('every switch and indicator sits where the study measured it', () {
    final measured = studyArtwork();
    const named = {
      'single': ExternalJackType.singleSwitch,
      'dual': ExternalJackType.dualSwitch,
    };
    for (final entry in named.entries) {
      final art = ExternalPedalArt.artwork[entry.value];
      expect(art, isNotNull, reason: entry.key);
      final source = measured[entry.key]!;
      expect(art!.size, source['size'], reason: '${entry.key} raster size');
      expect(
        art.switches,
        source['switches'],
        reason: '${entry.key} switch centres',
      );
      expect(
        art.indicators,
        source['leds'],
        reason: '${entry.key} indicator centres',
      );
    }
  }, skip: studySkip);

  for (final type in ExternalJackType.values) {
    testWidgets('${type.name} is drawn inside the space it is given', (
      tester,
    ) async {
      await tester.pumpApp(
        Center(
          child: SizedBox(
            width: 92,
            height: 130,
            child: ExternalPedalArt(type: type),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(ExternalPedalArt)),
        const Size(92, 130),
      );
      expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
    });
  }
}
