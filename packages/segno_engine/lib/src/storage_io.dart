import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:segno_engine/src/audio_engine.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';

/// The outcome of digesting a file range ([StorageIo.digestFile]).
///
/// Recovery tells a missing recording from a damaged one by this, not by a
/// separate existence check the file could change under.
sealed class FileDigest {
  const new();
}

/// The range was read whole: [sha256] is its digest, 64 lower-case hex
/// digits.
@immutable
final class FileDigested extends FileDigest {
  /// Creates a [FileDigested].
  const new(this.sha256);

  /// The digest.
  final String sha256;

  @override
  bool operator ==(Object other) =>
      other is FileDigested && other.sha256 == sha256;

  @override
  int get hashCode => sha256.hashCode;

  @override
  String toString() => 'FileDigested($sha256)';
}

/// Nothing exists at the path (or a directory on it is missing).
final class FileMissing extends FileDigest {
  /// Creates a [FileMissing].
  const new();
}

/// The file exists but is shorter than the range it must hold: damaged.
final class FileTruncated extends FileDigest {
  /// Creates a [FileTruncated].
  const new();
}

/// The file could not be read: not a regular file, no permission, or an I/O
/// error (a failing drive).
final class FileUnreadable extends FileDigest {
  /// Creates a [FileUnreadable].
  const new();
}

/// Recorded-audio identity and durable publication, without an engine.
///
/// Recorded audio is identified by the SHA-256 of its sample payload, so an
/// intact copy is recognised wherever it is and whatever it is called, and a
/// damaged or different file never passes for it (accepted behaviour 6.10).
/// Directory sync is what makes a rename durable: a bundle is published by
/// writing a temporary file, syncing it, renaming it into place and then
/// syncing the directory, and Dart has no way to do the last step itself.
///
/// None of this touches the audio engine, so a repository can hold one of
/// these beside its `AudioEngine`, and [NativeStorageIo] can be constructed
/// inside `Isolate.run` to digest a multi-gigabyte file off the UI isolate.
abstract interface class StorageIo {
  /// Begins the SHA-256 of bytes that come in parts. Its
  /// [StorageDigest.dispose] is called in every case.
  StorageDigest beginDigest();

  /// The SHA-256 of [bytes], as 64 lower-case hex digits.
  ///
  /// Hashed through a fixed native window ([NativeStorageIo.windowBytes]),
  /// so a layer of hundreds of megabytes is never copied whole.
  String digestBytes(Uint8List bytes);

  /// [digestBytes] a window at a time, with a turn of the event loop between
  /// them, so hashing hundreds of megabytes holds up no frame. [bytes] must
  /// not change until it completes.
  Future<String> digestBytesInSteps(Uint8List bytes);

  /// The SHA-256 of [length] bytes of the file at [path] starting at
  /// [offset]; a null [length] reads to the end of the file.
  ///
  /// [FileMissing] when nothing is there, [FileTruncated] when the file is
  /// shorter than the range (a damaged file never yields a digest of whatever
  /// is left in it), [FileUnreadable] otherwise. The file is read in 64 KiB
  /// chunks. Throws [ArgumentError] for an empty path or a negative range.
  FileDigest digestFile(String path, {int offset = 0, int? length});

  /// Makes the entries of the directory at [path] durable, so a rename into
  /// it survives a power cut.
  ///
  /// Throws a [FileSystemException], carrying the OS error, when the
  /// directory cannot be opened or the sync fails: a caller must not report
  /// a publication as durable when it is not.
  void syncDirectory(String path);

  /// Makes the file at [path] durable, its size and place in its directory's
  /// entry included.
  ///
  /// What a rename needs besides [syncDirectory] on a FAT volume: there the
  /// rename writes the new entry with size 0, and only the file's own sync
  /// fills it in (#1801). Throws a [FileSystemException], carrying the OS
  /// error, when the file cannot be opened or the sync fails.
  void syncFile(String path);

  /// Makes everything written to the volume that holds the directory at
  /// [path] durable, and flushes the device's cache: `syncfs(2)`, then an
  /// fsync of [path]. That is on Linux, the appliance; on macOS it is
  /// `F_FULLFSYNC` of [path] only.
  ///
  /// What a removable FAT volume needs before a write is reported done: a
  /// rename there writes the new entry with size 0, and the file's size
  /// reaches it only when its inode is written back, which [syncDirectory]
  /// does not do (#1797). Throws a [FileSystemException], carrying the OS
  /// error, when the directory cannot be opened or the sync fails.
  void syncVolume(String path);

  /// Renames [from] to [to] only if nothing is at [to], as one atomic step.
  ///
  /// A copy publishes its part this way, so a name another writer took
  /// meanwhile is never overwritten and no placeholder ever stands at the
  /// final name. [RenameOutcome.nameTaken] means nothing moved;
  /// [RenameOutcome.unsupported] means the kernel or the filesystem cannot
  /// refuse a replacement and nothing moved (the caller falls back). Throws a
  /// [FileSystemException] carrying the OS error for any other failure.
  RenameOutcome renameWithoutReplacing(String from, String to);

  /// Gives the file at [from] the second name [to] on the same volume (a hard
  /// link), so it stays whole while either name is left. Returns whether it
  /// did: false, with nothing changed, when [to] is taken, [from] is missing
  /// or the filesystem has no hard links. The caller then copies.
  bool linkFile(String from, String to);

  /// What is at [path], following links: a file, a directory, a link that
  /// leads nowhere, or [FileSystemEntityType.notFound].
  FileSystemEntityType typeOf(String path);

  /// The paths of the entries directly in the directory at [path]. Throws a
  /// [FileSystemException] when it cannot be listed.
  List<String> listDirectory(String path);

  /// Creates the directory at [path] and any missing parents. Throws a
  /// [FileSystemException] on failure.
  void createDirectory(String path);

  /// Deletes whatever is at [path], a directory with everything in it.
  /// Throws a [FileSystemException] when nothing is there or it cannot be
  /// deleted.
  void deleteEntry(String path);

  /// Renames the file or directory at [from] to [to], replacing a file at
  /// [to]. Throws a [FileSystemException] on failure.
  void renameEntry(String from, String to);

  /// Writes [text] to the file at [path] and flushes it to the device.
  /// Throws a [FileSystemException] on failure.
  void writeText(String path, String text);

  /// The lines of the file at [path]. Throws a [FileSystemException] when it
  /// cannot be read.
  List<String> readLines(String path);

  /// The size in bytes of the file at [path]. Throws a [FileSystemException]
  /// when it cannot be read.
  int fileLength(String path);
}

/// A digest whose bytes come in parts ([StorageIo.beginDigest]).
abstract interface class StorageDigest {
  /// Adds [bytes], which may change once this returns.
  void add(Uint8List bytes);

  /// The SHA-256 of everything added, as 64 lower-case hex digits. Once.
  String finish();

  /// Frees what the digest holds. Safe to call again.
  void dispose();
}

class _CollectedDigest implements StorageDigest {
  new(this._io);

  final StorageIo _io;
  final BytesBuilder _bytes = BytesBuilder();

  @override
  void add(Uint8List bytes) => _bytes.add(bytes);

  @override
  String finish() => _io.digestBytes(_bytes.takeBytes());

  @override
  void dispose() => _bytes.clear();
}

/// [StorageIo]'s directory and small-file calls, made with `dart:io`: they
/// need no native code. [NativeStorageIo] uses them, and so can a test's
/// own [StorageIo].
mixin DartIoEntries implements StorageIo {
  /// Collects the parts for [digestBytes].
  @override
  StorageDigest beginDigest() => _CollectedDigest(this);

  /// In one step, for an implementation whose digest is quick.
  @override
  Future<String> digestBytesInSteps(Uint8List bytes) async =>
      digestBytes(bytes);

  @override
  FileSystemEntityType typeOf(String path) => FileSystemEntity.typeSync(path);

  @override
  List<String> listDirectory(String path) => [
    for (final entity in Directory(path).listSync()) entity.path,
  ];

  @override
  void createDirectory(String path) =>
      Directory(path).createSync(recursive: true);

  @override
  void deleteEntry(String path) => Directory(path).deleteSync(recursive: true);

  @override
  void renameEntry(String from, String to) {
    if (FileSystemEntity.isDirectorySync(from)) {
      Directory(from).renameSync(to);
    } else {
      File(from).renameSync(to);
    }
  }

  @override
  void writeText(String path, String text) =>
      File(path).writeAsStringSync(text, flush: true);

  @override
  List<String> readLines(String path) => File(path).readAsLinesSync();

  @override
  int fileLength(String path) => File(path).lengthSync();
}

/// What [StorageIo.renameWithoutReplacing] did.
enum RenameOutcome {
  /// The file is at its new name.
  renamed,

  /// Something was already at the new name; nothing moved.
  nameTaken,

  /// This kernel or filesystem cannot refuse a replacement; nothing moved.
  unsupported,
}

/// The [StorageIo] backed by the native engine library. Its directory and
/// small-file calls are `dart:io`'s ([DartIoEntries]).
class NativeStorageIo with DartIoEntries implements StorageIo {
  /// Creates a [NativeStorageIo]. It works in any isolate: the calls bind to
  /// the package's code asset.
  const new();

  static const int _digestBytes = 32;

  /// `UINT64_MAX` as the native API spells "to the end of the file".
  static const int _toEnd = -1;

  /// The native window a digest copies through, a piece at a time: small
  /// enough that hashing one fits well inside a frame on the console.
  static const int windowBytes = 256 << 10;

  @override
  StorageDigest beginDigest() => _Hash();

  @override
  String digestBytes(Uint8List bytes) {
    final hash = _Hash();
    try {
      hash.add(bytes);
      return hash.finish();
    } finally {
      hash.dispose();
    }
  }

  @override
  Future<String> digestBytesInSteps(Uint8List bytes) async {
    final hash = _Hash();
    try {
      for (var at = 0; at < bytes.length; at += windowBytes) {
        if (at > 0) await Future<void>.delayed(Duration.zero);
        final left = bytes.length - at;
        hash.add(
          Uint8List.sublistView(
            bytes,
            at,
            at + (left < windowBytes ? left : windowBytes),
          ),
        );
      }
      return hash.finish();
    } finally {
      hash.dispose();
    }
  }

  static void _check(int code) {
    if (!EngineResult.fromCode(code).isOk) {
      throw EngineException(EngineResult.fromCode(code), 'digest failed');
    }
  }

  @override
  FileDigest digestFile(String path, {int offset = 0, int? length}) {
    if (path.isEmpty) throw ArgumentError.value(path, 'path');
    if (offset < 0) throw ArgumentError.value(offset, 'offset');
    if (length != null && length < 0) {
      throw ArgumentError.value(length, 'length');
    }
    final pathPtr = path.toNativeUtf8();
    final out = calloc<Uint8>(_digestBytes);
    try {
      final code = le_digest_file(
        pathPtr.cast(),
        offset,
        length ?? _toEnd,
        out,
      );
      return switch (code) {
        0 => FileDigested(_hex(out)),
        _ when code == le_result.LE_ERR_NOT_FOUND.value => const FileMissing(),
        _ when code == le_result.LE_ERR_TRUNCATED.value =>
          const FileTruncated(),
        _ => const FileUnreadable(),
      };
    } finally {
      calloc.free(out);
      malloc.free(pathPtr);
    }
  }

  @override
  void syncDirectory(String path) {
    final pathPtr = path.toNativeUtf8();
    final errorPtr = calloc<Int32>();
    try {
      final code = le_fs_sync_dir_errno(pathPtr.cast(), errorPtr);
      if (!EngineResult.fromCode(code).isOk) {
        final errno = errorPtr.value;
        throw FileSystemException(
          'could not sync the directory',
          path,
          errno == 0 ? null : OSError('sync failed', errno),
        );
      }
    } finally {
      calloc.free(errorPtr);
      malloc.free(pathPtr);
    }
  }

  @override
  void syncFile(String path) {
    final pathPtr = path.toNativeUtf8();
    final errorPtr = calloc<Int32>();
    try {
      final code = le_fs_sync_file_errno(pathPtr.cast(), errorPtr);
      if (!EngineResult.fromCode(code).isOk) {
        final errno = errorPtr.value;
        throw FileSystemException(
          'could not sync the file',
          path,
          errno == 0 ? null : OSError('sync failed', errno),
        );
      }
    } finally {
      calloc.free(errorPtr);
      malloc.free(pathPtr);
    }
  }

  @override
  void syncVolume(String path) {
    final pathPtr = path.toNativeUtf8();
    final errorPtr = calloc<Int32>();
    try {
      final code = le_fs_sync_volume_errno(pathPtr.cast(), errorPtr);
      if (!EngineResult.fromCode(code).isOk) {
        final errno = errorPtr.value;
        throw FileSystemException(
          'could not sync the volume',
          path,
          errno == 0 ? null : OSError('sync failed', errno),
        );
      }
    } finally {
      calloc.free(errorPtr);
      malloc.free(pathPtr);
    }
  }

  @override
  RenameOutcome renameWithoutReplacing(String from, String to) {
    final fromPtr = from.toNativeUtf8();
    final toPtr = to.toNativeUtf8();
    final errorPtr = calloc<Int32>();
    try {
      final code = le_fs_rename_noreplace(
        fromPtr.cast(),
        toPtr.cast(),
        errorPtr,
      );
      switch (EngineResult.fromCode(code)) {
        case EngineResult.ok:
          return RenameOutcome.renamed;
        case EngineResult.unsupported:
          return RenameOutcome.unsupported;
        case EngineResult.device when errorPtr.value == _eexist:
          return RenameOutcome.nameTaken;
        case EngineResult.device:
          throw FileSystemException(
            'could not rename to $to',
            from,
            OSError('rename failed', errorPtr.value),
          );
        case _:
          throw FileSystemException('could not rename to $to', from);
      }
    } finally {
      calloc.free(errorPtr);
      malloc
        ..free(toPtr)
        ..free(fromPtr);
    }
  }

  @override
  bool linkFile(String from, String to) {
    final fromPtr = from.toNativeUtf8();
    final toPtr = to.toNativeUtf8();
    final errorPtr = calloc<Int32>();
    try {
      final code = le_fs_link(fromPtr.cast(), toPtr.cast(), errorPtr);
      return EngineResult.fromCode(code).isOk;
    } finally {
      calloc.free(errorPtr);
      malloc
        ..free(toPtr)
        ..free(fromPtr);
    }
  }

  static const int _eexist = 17;

  static String _hex(Pointer<Uint8> digest) {
    final buffer = StringBuffer();
    for (final byte in digest.asTypedList(_digestBytes)) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}

/// A SHA-256 under way, copied through a native window.
class _Hash implements StorageDigest {
  new() {
    NativeStorageIo._check(
      le_digest_begin(_state.cast(), LE_DIGEST_STATE_BYTES),
    );
  }

  final Pointer<Uint64> _state = calloc<Uint64>(LE_DIGEST_STATE_BYTES ~/ 8);
  final Pointer<Uint8> _window = malloc<Uint8>(NativeStorageIo.windowBytes);
  final Pointer<Uint8> _out = calloc<Uint8>(NativeStorageIo._digestBytes);
  bool _disposed = false;

  @override
  void add(Uint8List bytes) {
    for (var at = 0; at < bytes.length;) {
      final left = bytes.length - at;
      final count = left < NativeStorageIo.windowBytes
          ? left
          : NativeStorageIo.windowBytes;
      _window.asTypedList(count).setRange(0, count, bytes, at);
      NativeStorageIo._check(
        le_digest_update(_state.cast(), _window.cast(), count),
      );
      at += count;
    }
  }

  @override
  String finish() {
    NativeStorageIo._check(le_digest_end(_state.cast(), _out));
    return NativeStorageIo._hex(_out);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    calloc
      ..free(_out)
      ..free(_state);
    malloc.free(_window);
  }
}
