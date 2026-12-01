import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

/// NativeStorageIo's directory and small-file calls, which are dart:io's
/// ([DartIoEntries]).
void main() {
  late Directory dir;
  const io = NativeStorageIo();

  setUp(() => dir = Directory.systemTemp.createTempSync('storage-entries'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('creates, lists, types, renames and deletes entries', () {
    final nested = '${dir.path}/a/b';
    io.createDirectory(nested);
    expect(io.typeOf(nested), FileSystemEntityType.directory);

    io.writeText('$nested/list', 'one\ntwo');
    expect(io.typeOf('$nested/list'), FileSystemEntityType.file);
    expect(io.readLines('$nested/list'), ['one', 'two']);
    expect(io.fileLength('$nested/list'), 7);
    expect(io.listDirectory('${dir.path}/a'), ['${dir.path}/a/b']);

    io
      ..renameEntry('$nested/list', '$nested/moved')
      ..renameEntry(nested, '${dir.path}/a/c');
    expect(io.typeOf('${dir.path}/a/c/moved'), FileSystemEntityType.file);

    io.deleteEntry('${dir.path}/a/c/moved');
    expect(io.typeOf('${dir.path}/a/c/moved'), FileSystemEntityType.notFound);
    io.deleteEntry('${dir.path}/a');
    expect(io.typeOf('${dir.path}/a'), FileSystemEntityType.notFound);
  });

  test('a missing entry throws a FileSystemException', () {
    final missing = '${dir.path}/missing';
    expect(
      () => io.listDirectory(missing),
      throwsA(isA<FileSystemException>()),
    );
    expect(() => io.deleteEntry(missing), throwsA(isA<FileSystemException>()));
    expect(() => io.readLines(missing), throwsA(isA<FileSystemException>()));
    expect(() => io.fileLength(missing), throwsA(isA<FileSystemException>()));
  });
}
