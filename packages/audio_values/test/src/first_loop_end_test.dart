import 'package:audio_values/audio_values.dart';
import 'package:test/test.dart';

void main() {
  group(FirstLoopEnd, () {
    test('is after its bars only with a tempo that loops follow and a click '
        'that is on', () {
      for (final (follows, timed, click, end)
          in const <(bool, bool, ClickMode?, FirstLoopEnd)>[
            (true, true, .recFirst, .byItself),
            (true, true, .off, .needsClick),
            (true, true, null, .needsClick),
            (true, false, .off, .needsTempo),
            (false, false, .off, .byPress),
          ]) {
        expect(
          FirstLoopEnd.of(follows: follows, timed: timed, click: click),
          end,
        );
      }
    });
  });
}
