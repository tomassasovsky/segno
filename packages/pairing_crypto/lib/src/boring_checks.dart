import 'dart:ffi';

import 'package:boring/boring.dart';

/// Throws a [StateError] unless [result] of a BoringSSL call says success.
void check(int result) => result == 1 ? null : _fail();

/// [pointer], or a [StateError] when BoringSSL gave none.
Pointer<T> checked<T extends NativeType>(Pointer<T> pointer) =>
    pointer != nullptr ? pointer : _fail();

// Only when memory runs out: no input of a caller leads here.
// coverage:ignore-start
Never _fail() =>
    throw StateError(extractBoringSslError() ?? 'BoringSSL failed');
// coverage:ignore-end
