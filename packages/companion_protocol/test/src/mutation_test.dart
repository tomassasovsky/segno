import 'dart:convert';
import 'dart:math';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:test/test.dart';

import '../helpers/examples.dart';

/// What a broken or hostile sender may put anywhere.
const List<Object?> _junk = [
  null, true, 0, -1, 1.5, 1e300, 1 << 62, //
  '', '-1', '0x10', 'track:', 'æ\u0000', '+275760-09-14', '999999-12-31',
  <Object?>[],
  [
    [
      <Object?>[null],
    ],
  ],
  <String, Object?>{},
  {'0': 1, 'x': null, 'look': 2},
];

/// [json] with one part taken out, renamed or replaced.
Object? _mutated(Object? json, Random random) {
  final children = switch (json) {
    final Map<String, Object?> map => map.keys.toList(),
    final List<Object?> list => [for (var i = 0; i < list.length; i++) i],
    _ => const <Object>[],
  };
  if (children.isEmpty || random.nextInt(4) == 0) {
    return _junk[random.nextInt(_junk.length)];
  }
  final child = children[random.nextInt(children.length)];
  if (json is List<Object?>) {
    final list = [...json];
    if (random.nextInt(4) == 0) return list..removeAt(child as int);
    return list..[child as int] = _mutated(list[child], random);
  }
  final map = {...json! as Map<String, Object?>};
  return switch (random.nextInt(5)) {
    0 => map..remove(child),
    1 => map..['$child?'] = map.remove(child),
    _ => map..[child as String] = _mutated(map[child], random),
  };
}

/// [text] with a few of its characters changed, or cut short.
String _garbled(String text, Random random) {
  if (random.nextInt(4) == 0) {
    return text.substring(0, random.nextInt(text.length));
  }
  final units = [...text.codeUnits];
  for (var i = 0; i <= random.nextInt(3); i++) {
    units[random.nextInt(units.length)] = random.nextInt(128);
  }
  return String.fromCharCodes(units);
}

void _expectSafe(WireValue? Function(String) decode, String frame) {
  final WireValue? value;
  try {
    value = decode(frame);
  } on CompanionFormatException {
    return;
  } on Object catch (error) {
    fail('$error for $frame');
  }
  // What was read can be sent on.
  if (value != null) CompanionCodec.encode(value);
}

void main() {
  group('a broken frame throws $CompanionFormatException or is read', () {
    final cases = <String, (WireValue, WireValue? Function(String))>{
      for (final MapEntry(key: name, :value) in clientExamples.entries)
        name: (value, CompanionCodec.decodeClient),
      for (final MapEntry(key: name, :value) in serverExamples.entries)
        name: (value, CompanionCodec.decodeServer),
      for (final MapEntry(:key, :value) in stateExamples.entries)
        stateFixture(key): (
          Patch(revision: 1, state: {key: value}),
          CompanionCodec.decodeServer,
        ),
      for (final MapEntry(key: name, :value) in bodyExamples.entries)
        name: (value, (body) => decodeBody(name, body)),
    };
    for (final MapEntry(key: name, value: (example, decode)) in cases.entries) {
      test(name, () {
        final random = Random(name.length);
        final frame = CompanionCodec.encode(example);
        for (var i = 0; i < 400; i++) {
          _expectSafe(decode, jsonEncode(_mutated(jsonDecode(frame), random)));
          _expectSafe(decode, _garbled(frame, random));
        }
      });
    }
  });
}
