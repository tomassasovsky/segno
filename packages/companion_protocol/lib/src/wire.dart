import 'dart:convert';
import 'dart:typed_data';

import 'package:equatable/equatable.dart';

/// A value that goes over the link as a JSON object.
abstract class WireValue extends Equatable {
  /// Creates a [WireValue].
  const new();

  /// Its JSON, without the fields that are null.
  Map<String, Object?> toJson();
}

/// What came over the link is not what the protocol says.
class CompanionFormatException implements Exception {
  /// Creates a [CompanionFormatException] about [what].
  const new(this.what);

  /// The field or the part that is wrong. Never its content, which can be a
  /// proof or a token.
  final String what;

  @override
  String toString() => 'CompanionFormatException: $what';
}

/// Reads the fields of a decoded JSON object. Each reader throws a
/// [CompanionFormatException] for a missing field and for one of the wrong
/// type.
extension WireFields on Map<String, Object?> {
  /// The field [key].
  T read<T extends Object>(String key) => _typed<T>(this[key], key);

  /// The field [key], or null when it is missing.
  T? readOrNull<T extends Object>(String key) =>
      this[key] == null ? null : read<T>(key);

  /// The number [key]. JSON writes `1` for `1.0`, so both are read, and a
  /// number too large for a double is refused.
  double readDouble(String key) => _finite(this[key], key);

  /// The number [key], or null when it is missing.
  double? readDoubleOrNull(String key) =>
      this[key] == null ? null : readDouble(key);

  /// The bytes [key], which go over the link as base64.
  Uint8List readBytes(String key) {
    try {
      return base64Decode(read(key));
    } on FormatException {
      throw CompanionFormatException(key);
    }
  }

  /// The value of [values] that [key] names.
  T readEnum<T extends Enum>(String key, List<T> values) {
    final name = read<String>(key);
    for (final value in values) {
      if (value.name == name) return value;
    }
    throw CompanionFormatException(key);
  }

  /// The value of [values] that [key] names, or null when it is missing.
  T? readEnumOrNull<T extends Enum>(String key, List<T> values) =>
      this[key] == null ? null : readEnum(key, values);

  /// The object [key], through [parse].
  T readObject<T>(String key, T Function(Map<String, Object?>) parse) =>
      parse(read<Map<String, Object?>>(key));

  /// The list [key], whose items are all [T].
  List<T> readList<T extends Object>(String key) => [
    for (final item in read<List<Object?>>(key)) _typed<T>(item, key),
  ];

  /// The list of objects [key], each through [parse].
  List<T> readObjects<T>(String key, T Function(Map<String, Object?>) parse) =>
      [for (final item in readList<Map<String, Object?>>(key)) parse(item)];

  /// The object [key], whose keys are numbers and whose values are all [V].
  Map<int, V> readNumbered<V extends Object>(String key) => {
    for (final MapEntry(key: number, :value) in read<Map<String, Object?>>(
      key,
    ).entries)
      parseWireInt(number) ?? (throw CompanionFormatException(key)): _typed<V>(
        value,
        key,
      ),
  };

  /// The object [key], whose keys are numbers and whose values are names of
  /// [values].
  Map<int, T> readNumberedEnum<T extends Enum>(String key, List<T> values) => {
    for (final MapEntry(key: number, value: name) in readNumbered<String>(
      key,
    ).entries)
      number: {key: name}.readEnum(key, values),
  };
}

T _typed<T extends Object>(Object? value, String what) =>
    value is T ? value : throw CompanionFormatException(what);

double _finite(Object? value, String what) {
  final number = _typed<num>(value, what).toDouble();
  return number.isFinite ? number : throw CompanionFormatException(what);
}

/// The first item of [pair] as a finite number and the second as a text.
(double, String) readNumberAndText(List<Object?> pair, String what) =>
    pair.length == 2
    ? (_finite(pair.first, what), _typed<String>(pair.last, what))
    : throw CompanionFormatException(what);

/// [text] as a number from 0, written the one way the protocol writes it, or
/// null.
int? parseWireInt(String text) {
  final number = int.tryParse(text);
  return number != null && number >= 0 && '$number' == text ? number : null;
}

/// [map] with its keys as JSON needs them, and its values by their names.
Map<String, Object?> numberedNamesJson(Map<int, Enum> map) => numberedJson({
  for (final MapEntry(:key, :value) in map.entries) key: value.name,
});

/// [map] with its keys as JSON needs them.
Map<String, Object?> numberedJson(Map<int, Object?> map) => {
  for (final MapEntry(:key, :value) in map.entries) '$key': value,
};
