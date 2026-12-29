import 'dart:async';

/// A value whose every listener gets it at once, and again when it changes.
/// Of changes made in one go, a listener gets the last one alone.
class Latest<T> {
  /// Creates a [Latest] of [_value].
  new(this._value);

  final StreamController<T> _changes = StreamController.broadcast();
  T _value;

  /// The value now.
  T get value => _value;

  set value(T value) {
    if (value == _value) return;
    _value = value;
    _changes.add(value);
  }

  /// The value now, and after each change.
  Stream<T> get stream => Stream.multi((listener) {
    listener
      ..add(_value)
      ..onCancel = _changes.stream.listen((value) {
        // It comes a moment later. An older value would look like a step back
        // to a listener that knows the newer one.
        if (value == _value) listener.addSync(value);
      }).cancel;
  });
}
