/// A minimal asynchronous key-value persistence boundary.
///
/// Repositories depend on this interface and inject `FakeKeyValueStore` in
/// tests. The app constructs the implementation for its platform.
///
/// A change holds for every read from the moment it is made. Whether it is on
/// the drive when its future completes is the implementation's to say; [save]
/// and [flush] are for a caller that has to know.
abstract class KeyValueStore {
  /// Lets implementations be constant.
  const new();

  /// Reads the integer stored at [key], or `null` if absent.
  Future<int?> getInt(String key);

  /// Persists the integer [value] at [key].
  Future<void> setInt(String key, int value);

  /// Reads the string stored at [key], or `null` if absent.
  Future<String?> getString(String key);

  /// Persists the string [value] at [key].
  Future<void> setString(String key, String value);

  /// Reads the boolean stored at [key], or `null` if absent.
  Future<bool?> getBool(String key);

  /// Persists the boolean [value] at [key].
  Future<void> setBool(String key, {required bool value});

  /// Reads the double stored at [key], or `null` if absent.
  Future<double?> getDouble(String key);

  /// Persists the double [value] at [key].
  Future<void> setDouble(String key, double value);

  /// Removes any value stored at [key].
  Future<void> remove(String key);

  /// Removes all values.
  Future<void> clear();

  /// Sets every one of [values], or removes a key whose value is null. An
  /// implementation that can keeps them all or none.
  Future<void> setAll(Map<String, Object?> values) async {
    for (final MapEntry(:key, :value) in values.entries) {
      await switch (value) {
        null => remove(key),
        final int value => setInt(key, value),
        final double value => setDouble(key, value),
        final bool value => setBool(key, value: value),
        final String value => setString(key, value),
        _ => throw ArgumentError.value(value, key, 'not a stored type'),
      };
    }
  }

  /// [setAll] for a caller that waits to tell the player, with nothing in
  /// force yet: completes when [values] are on the drive, or throws and has
  /// the old ones back.
  Future<void> save(Map<String, Object?> values) => setAll(values);

  /// Completes when every change made so far is on the drive, or throws. The
  /// changes hold either way.
  Future<void> flush() async {}
}

/// The store could not be read, or a change could not be written.
class KeyValueStoreException implements Exception {
  /// Creates a [KeyValueStoreException] for what [cause] stopped.
  const new(this.message, this.cause);

  /// What the store could not do.
  final String message;

  /// Why, usually a `FileSystemException`.
  final Object cause;

  @override
  String toString() => 'KeyValueStoreException: $message: $cause';
}
