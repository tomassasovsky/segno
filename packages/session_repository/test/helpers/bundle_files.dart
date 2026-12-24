import 'dart:convert';
import 'dart:io';

import 'package:session_repository/session_repository.dart';

/// The path of the file the manifest of the bundle [dir] names for a layer:
/// its audio, or with [heard] its heard image. Null when it names none.
String? layerPath(
  String dir, {
  int track = 0,
  int lane = 0,
  int layer = 0,
  bool heard = false,
}) {
  final json = jsonDecode(
    File('$dir/${Session.manifestName}').readAsStringSync(),
  ) as Map<String, dynamic>;
  final tracks = (json['tracks'] as List).cast<Map<String, dynamic>>();
  final lanes = (tracks[track]['lanes'] as List).cast<Map<String, dynamic>>();
  final layers = (lanes[lane]['layers'] as List).cast<Map<String, dynamic>>();
  if (layer >= layers.length) return null;
  final file = layers[layer][heard ? 'heard' : 'file'];
  return file == null ? null : '$dir/$file';
}

/// The recordings in the bundle [dir], by name.
List<String> audioFiles(String dir) => [
  for (final file in Directory(
    '$dir/${SessionRepository.audioFolder}',
  ).listSync())
    file.uri.pathSegments.last,
]..sort();

/// Takes the identities out of the manifest of the bundle [dir]: a session
/// saved before they were (SEG-58), whose audio cannot be checked.
void dropIdentities(String dir) {
  final file = File('$dir/${Session.manifestName}');
  final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final tracks = (json['tracks'] as List).cast<Map<String, dynamic>>();
  for (final track in tracks) {
    for (final lane in (track['lanes'] as List).cast<Map<String, dynamic>>()) {
      for (final layer
          in (lane['layers'] as List).cast<Map<String, dynamic>>()) {
        layer
          ..remove('audioId')
          ..remove('heardAudio');
      }
    }
  }
  file.writeAsStringSync(jsonEncode(json));
}
