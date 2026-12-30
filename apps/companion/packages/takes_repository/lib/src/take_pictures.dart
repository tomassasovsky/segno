import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:takes_repository/src/take_store.dart';

/// Keeps the pictures of takes on this device.
class TakePictures {
  /// Creates a [TakePictures].
  new({required this._link, required this._documents});

  final ConsoleLinkClient _link;
  final DocumentStore _documents;

  /// The picture of the take [id], each peak 0 to 255: the one that is here,
  /// or the console's, which is kept. Null while the console gives none, or
  /// when none is here and there is no [access] to a console.
  Future<Uint8List?> of(String id, {required ConsoleAccess? access}) async {
    final kept = await _fileOf(id);
    try {
      final peaks = await kept?.readAsBytes();
      // One that was cut short is asked for again.
      if (peaks?.length == kPeakCount) return peaks;
    } on FileSystemException {
      // None is here.
    }
    if (access == null) return null;
    final Uint8List peaks;
    try {
      peaks = await _link.takePeaks(access, id);
    } on LinkException {
      return null;
    }
    try {
      await kept?.writeAsBytes(peaks);
    } on FileSystemException {
      // The console gives it again.
    }
    return peaks;
  }

  /// Forgets the picture of the take [id]: its sound is another one now.
  Future<void> drop(String id) async {
    try {
      await (await _fileOf(id))?.delete();
    } on FileSystemException {
      // There was none.
    }
  }

  Future<File?> _fileOf(String id) async {
    try {
      final folder = await _documents.folder('peaks');
      return File('$folder/${TakeStore.safe(id)}');
    } on DocumentStoreException {
      return null;
    }
  }
}
