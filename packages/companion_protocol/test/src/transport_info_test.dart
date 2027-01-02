import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

import '../helpers/examples.dart';

void main() {
  group(TransportInfo, () {
    test('of a console that says nothing of half or twice the bars has '
        'neither', () {
      final json = stateExamples[StateKeys.transport]!.toJson()
        ..remove('canHalve')
        ..remove('canDouble');

      final transport = TransportInfo.fromJson(json);

      expect(transport.canHalve, isFalse);
      expect(transport.canDouble, isFalse);
    });
  });
}
