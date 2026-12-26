import 'dart:async';

/// A value whose every listener gets it at once, and again when it changes.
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
      ..onCancel = _changes.stream.listen(listener.add).cancel;
  });
}
