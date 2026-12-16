import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_art/instrument_art.dart';

void main() {
  final manifest = jsonDecode(
    File('assets/manifest.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final sounds = (manifest['sounds'] as List<dynamic>)
      .cast<Map<String, dynamic>>();

  test('lists the nineteen sounds, each with its picture', () {
    expect(sounds, hasLength(19));
    for (final sound in sounds) {
      final id = sound['id'] as String;
      expect(sound['file'], 'sounds/$id.png');
      expect(instrumentArtAsset(id), 'assets/${sound['file']}');
      final file = File(instrumentArtAsset(id));
      expect(file.existsSync(), isTrue, reason: id);
      expect(file.lengthSync(), sound['bytes'], reason: id);
    }
  });

  test('bundles nothing the manifest does not list', () {
    final listed = {for (final s in sounds) 'assets/${s['file']}'};
    final bundled = Directory('assets/sounds')
        .listSync()
        .whereType<File>()
        .map((f) => f.path)
        .toSet();
    expect(bundled, listed);
  });
}
