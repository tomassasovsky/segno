import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

/// The pictures cost the most of a page, so one is drawn again only when it
/// looks different.
void main() {
  group('A picture is drawn again when it changes, and only then:', () {
    final peaks = Uint8List.fromList([10, 200, 30]);
    final playhead = ValueNotifier<double?>(null);
    final loop = LoopSound(peaks: peaks, position: () => 0, isPlaying: false);
    const red = Color(0xFFFF6B4A);
    const blue = Color(0xFF45AEFF);

    LevelFader fader(Color color) => LevelFader(
      axis: Axis.vertical,
      label: 'Bass level',
      text: '0.0 dB',
      number: '0.0',
      value: .5,
      color: color,
      loop: loop,
      onChanged: (_) {},
    );
    CompanionKnob knob(Color color) => CompanionKnob(
      label: 'Low',
      text: '52%',
      value: .5,
      color: color,
      onChanged: (_) {},
    );

    final pictures = <String, (Widget Function(), Widget)>{
      'an icon': (
        () => CompanionIcon(CompanionIcons.play, color: Color(red.toARGB32())),
        const CompanionIcon(CompanionIcons.stop, color: red),
      ),
      'the ground': (
        () => CompanionGround(child: SizedBox(key: UniqueKey())),
        // It never changes.
        const CompanionGround(child: SizedBox()),
      ),
      'a fader': (() => fader(red), fader(blue)),
      'a knob': (() => knob(red), knob(blue)),
      'a slider': (
        () => LevelSlider(
          label: 'Volume',
          text: '0.0 dB',
          value: .5,
          color: red,
          onChanged: (_) {},
        ),
        LevelSlider(
          label: 'Volume',
          text: '0.0 dB',
          value: .5,
          color: blue,
          onChanged: (_) {},
        ),
      ),
      'a loop': (
        () => WaveBars(peaks: peaks, color: red),
        WaveBars(peaks: peaks, color: red, step: 3),
      ),
      'the playhead': (
        () => Playhead(position: playhead),
        Playhead(position: ValueNotifier(null)),
      ),
      'an empty place': (
        () => DashedBox(radius: 9, child: SizedBox(key: UniqueKey())),
        const DashedBox(radius: 8, child: SizedBox()),
      ),
    };

    for (final MapEntry(key: name, value: (build, changed))
        in pictures.entries) {
      testWidgets(name, (tester) async {
        Future<List<CustomPainter>> painters(Widget picture) async {
          await tester.pumpLook(
            Center(
              child: SizedBox(
                key: const ValueKey('frame'),
                width: 200,
                height: 200,
                child: Center(child: picture),
              ),
            ),
          );
          return [
            for (final paint in tester.widgetList<CustomPaint>(
              find.descendant(
                of: find.byType(picture.runtimeType).last,
                matching: find.byType(CustomPaint),
              ),
            ))
              ?paint.painter,
          ];
        }

        final first = await painters(build());
        final same = await painters(build());
        final other = await painters(changed);

        expect(first, isNotEmpty);
        for (final (index, painter) in first.indexed) {
          expect(same[index].shouldRepaint(painter), isFalse);
          expect(
            other[index].shouldRepaint(painter),
            changed is! CompanionGround,
          );
        }
      });
    }
  });
}
