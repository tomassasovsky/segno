import 'package:flutter_test/flutter_test.dart';
import 'package:segno/library/application/audio_export.dart';

void main() {
  test('driveSafeName keeps what FAT32 and exFAT accept', () {
    expect(driveSafeName('Song: take 2?'), 'Song- take 2-');
    expect(driveSafeName(r'a/b\c<d>e|f"g*h'), 'a-b-c-d-e-f-g-h');
    expect(driveSafeName('Night set. '), 'Night set');
    expect(driveSafeName('...'), '-');
    expect(driveSafeName('Evening loop · Take 1'), 'Evening loop · Take 1');
  });
}
