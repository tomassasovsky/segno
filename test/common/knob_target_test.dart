import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/knob_target.dart';

import '../helpers/helpers.dart';

void main() {
  group(KnobTarget, () {
    testWidgets('can be landed on and marked, and a press runs it', (
      tester,
    ) async {
      var presses = 0;
      await tester.pumpApp(
        KnobTarget(
          onPress: () => presses++,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => presses++,
            child: const SizedBox.square(dimension: 60),
          ),
        ),
      );
      expectKnobReachesEveryTap(tester);

      FocusManager.instance.primaryFocus!.nextFocus();
      await tester.pump();
      Actions.invoke(
        FocusManager.instance.primaryFocus!.context!,
        const ActivateIntent(),
      );
      expect(presses, 1);
    });

    testWidgets('leaves Enter and Space to the page above it', (tester) async {
      var presses = 0;
      final keys = <LogicalKeyboardKey>[];
      await tester.pumpApp(
        Focus(
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent) keys.add(event.logicalKey);
            return KeyEventResult.handled;
          },
          child: KnobTarget(
            onPress: () => presses++,
            child: const SizedBox.square(dimension: 60),
          ),
        ),
      );
      FocusManager.instance.primaryFocus!.nextFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(keys, [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]);
      expect(presses, 0);
    });
  });
}
