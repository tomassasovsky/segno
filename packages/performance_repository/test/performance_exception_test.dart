import 'package:flutter_test/flutter_test.dart';
import 'package:performance_repository/performance_repository.dart';

void main() {
  test('a take that is not saved says why', () {
    expect(
      const PerformanceTakeNotSaved('/takes/a').toString(),
      'the take in /takes/a is not saved',
    );
    expect(
      const PerformanceTakeNotSaved('/takes/a', driveLost: true).toString(),
      'the take in /takes/a is not saved: its drive is gone',
    );
    expect(
      const PerformanceTakeNotSaved('/takes/a', moved: true).toString(),
      'the take in /takes/a is not saved: it is no longer there',
    );
  });
}
