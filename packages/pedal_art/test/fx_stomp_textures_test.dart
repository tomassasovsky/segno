// The tiles load once in a process: a run of its own keeps the failure here
// from the suites that draw with them.
@Tags(['skip_very_good_optimization'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_art/pedal_art.dart';

void main() {
  test('every tile a pedal is painted with is one the tool writes, at its '
      'scale', () {
    final tool = File('../../tool/stomp_textures.py').readAsStringSync();
    final scales = {
      for (final m in RegExp(
        r"'(\w+)': (\d+(?:\.\d+)?)",
      ).allMatches(RegExp(r'SCALES = \{([^}]*)\}').firstMatch(tool)!.group(1)!))
        m.group(1)!: double.parse(m.group(2)!),
    };
    final finishes = RegExp(r"'(\w+)'")
        .allMatches(
          RegExp(r'FINISHES = \(([^)]*)\)').firstMatch(tool)!.group(1)!,
        )
        .map((m) => m.group(1)!)
        .toSet();

    expect(FxStompTextures.assets.keys.toSet(), finishes);
    expect(FxStompTextures.scales, scales);
    for (final asset in FxStompTextures.assets.values) {
      // An asset's key is its path in the repo.
      expect(File('../../$asset').existsSync(), isTrue, reason: asset);
    }
  });

  testWidgets('a tile that does not load is reported and left out, and the '
      'others still load', (tester) async {
    final broken = FxStompTextures.assets['flake']!;
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      'flutter/assets',
      (message) async {
        final key = Uri.decodeFull(utf8.decode(message!.buffer.asUint8List()));
        return key == broken
            ? null
            : File('../../$key').readAsBytesSync().buffer.asByteData();
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMessageHandler(
        'flutter/assets',
        null,
      ),
    );
    final failed = <String>[];

    await tester.runAsync(
      () => FxStompTextures.instance.load(
        onError: (asset, error) => failed.add(asset),
      ),
    );

    expect(failed, [broken]);
    expect(
      FxStompTextures.instance.images.value.keys,
      unorderedEquals(
        FxStompTextures.assets.keys.where((name) => name != 'flake'),
      ),
    );
  });
}
