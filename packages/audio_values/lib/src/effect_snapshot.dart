import 'package:meta/meta.dart';

/// One effect entry of a chain as a performance snapshot records it: the
/// engine's canonical wire map, held unmodifiable and otherwise opaque. The
/// looper repository builds it from its effect model; the performance
/// repository writes it into a take's manifest and reads it back.
@immutable
class EffectSnapshot {
  /// Wraps [json], the entry's canonical wire map, in an unmodifiable copy.
  new(Map<String, dynamic> json)
    : _json = Map<String, dynamic>.unmodifiable(json);

  final Map<String, dynamic> _json;

  /// The entry's canonical wire map, as the manifest records it.
  Map<String, dynamic> toJson() => _json;
}
