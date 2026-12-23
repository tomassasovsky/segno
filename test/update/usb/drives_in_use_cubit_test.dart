import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/update/usb/cubit/drives_in_use_cubit.dart';

void main() {
  test('names the drives an operation uses, and lets go when it ends '
      '(SEG-187)', () async {
    final guards = GuardRegistry()
      ..enter(
        GuardKind.capture,
        const GuardScope.internal(),
        purpose: 'recording',
      );
    final backup = guards.enter(
      GuardKind.transfer,
      const GuardScope.removable(3),
      purpose: 'backup',
    );
    final cubit = DrivesInUseCubit(
      guards: guards,
      interval: const Duration(milliseconds: 1),
    );
    addTearDown(cubit.close);
    expect(cubit.state, {3});

    final freed = cubit.stream.first;
    backup.release();
    expect(await freed, isEmpty);
  });
}
