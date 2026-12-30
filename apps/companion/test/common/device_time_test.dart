import 'package:companion/common/device_time.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/helpers.dart';

void main() {
  group(DeviceTime, () {
    testWidgets('is the time that the loops are on', (tester) async {
      final clock = pretendConsole().clock;
      late BuildContext context;
      await tester.pumpWidget(
        Builder(
          builder: (built) {
            context = built;
            return const SizedBox();
          },
        ),
      );
      final now = DeviceTime.of(context);

      final before = clock.now;
      final between = now();

      expect(between, inInclusiveRange(before, clock.now));
    });

    testWidgets('is the one that is provided, also when that changes', (
      tester,
    ) async {
      final times = <int>[];
      final child = Builder(
        builder: (context) {
          times.add(DeviceTime.of(context)());
          return const SizedBox();
        },
      );

      await tester.pumpWidget(DeviceTime(now: () => 1, child: child));
      await tester.pumpWidget(DeviceTime(now: () => 2, child: child));

      expect(times, [1, 2]);
    });
  });
}
