import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/run_segno.dart';

void main() {
  group('runsFxWorkers', () {
    test('only the native engine on the appliance runs FX workers', () {
      expect(runsFxWorkers(appliance: true, nativeEngine: true), isTrue);
      expect(runsFxWorkers(appliance: true, nativeEngine: false), isFalse);
      expect(runsFxWorkers(appliance: false, nativeEngine: true), isFalse);
      expect(runsFxWorkers(appliance: false, nativeEngine: false), isFalse);
    });
  });
}
