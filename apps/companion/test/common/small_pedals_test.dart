import 'package:companion/common/small_pedals.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

void main() {
  group(SmallPedal, () {
    testWidgets('has as many knobs as the pedal it is a picture of', (
      tester,
    ) async {
      for (final MapEntry(key: look, value: spec) in kFxStompSpecs.entries) {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SmallPedal(look: look, on: true),
          ),
        );
        final pedal = tester.widget<FxStompPedal>(find.byType(FxStompPedal));
        expect(pedal.face.knobs, hasLength(spec.knobs), reason: look);
      }
    });
  });
}
