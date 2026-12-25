import 'dart:io';
import 'dart:isolate';

import 'package:segno_engine/segno_engine.dart' show FileDigested, StorageIo;
import 'package:session_repository/src/models/session.dart';
import 'package:session_repository/src/models/session_audio_repair.dart';
import 'package:wav_codec/wav_codec.dart';

/// How many files are checked at once. The console has four cores, and one
/// stays free for the audio and the screen.
const int _checkers = 3;

/// Bytes in the samples of the image [identity] describes.
int dataBytesOf(SessionAudioIdentity identity) =>
    identity.frames * identity.channels * 4;

/// What is wrong with the file at [path] as the WAV a save writes for
/// [identity]: its size, its header and the digest of its samples. Null when
/// it is exactly that. Reads the whole file: run it off the UI isolate.
AudioProblem? audioProblemOf(
  StorageIo io,
  String path,
  SessionAudioIdentity identity,
) {
  final file = File(path);
  if (!file.existsSync()) return AudioProblem.missing;
  final dataBytes = dataBytesOf(identity);
  try {
    if (file.lengthSync() != WavCodec.headerBytes + dataBytes) {
      return AudioProblem.damaged;
    }
    final header = WavCodec.float32Header(
      dataBytes: dataBytes,
      sampleRate: identity.sampleRate,
      channels: identity.channels,
    );
    final opened = file.openSync();
    try {
      final stored = opened.readSync(header.length);
      for (var i = 0; i < header.length; i++) {
        if (stored[i] != header[i]) return AudioProblem.damaged;
      }
    } finally {
      opened.closeSync();
    }
  } on FileSystemException {
    return AudioProblem.damaged;
  }
  final digest = io.digestFile(path, offset: WavCodec.headerBytes);
  return digest is FileDigested && 'sha256:${digest.sha256}' == identity.audioId
      ? null
      : AudioProblem.damaged;
}

/// Whether the file at [path] is exactly the image [identity] describes, read
/// off the UI isolate.
Future<bool> holdsAudio(
  StorageIo io,
  String path,
  SessionAudioIdentity identity,
) => Isolate.run(() => audioProblemOf(io, path, identity) == null);

/// Every recording [session] names that the bundle [directory] does not hold
/// as it was recorded, in the order of the tracks. Reads every file whole,
/// off the UI isolate. One saved before identities were is only looked for:
/// what it should hold is not known.
Future<List<AudioToRepair>> audioToRepair(
  StorageIo io,
  String directory,
  Session session,
) async {
  final places = <String, List<AudioPlace>>{};
  final identities = <String, SessionAudioIdentity?>{};
  void add(String file, SessionAudioIdentity? identity, AudioPlace place) {
    (places[file] ??= []).add(place);
    identities[file] ??= identity;
  }

  for (final track in session.tracks) {
    for (final lane in track.lanes) {
      for (final (i, layer) in lane.layers.indexed) {
        add(
          layer.file,
          layer.identity,
          AudioPlace(channel: track.channel, lane: lane.lane, layer: i),
        );
        final heard = layer.heard;
        if (heard != null) {
          add(
            heard,
            layer.heardIdentity,
            AudioPlace(
              channel: track.channel,
              lane: lane.lane,
              layer: i,
              heard: true,
            ),
          );
        }
      }
    }
  }
  final problems = await _problemsOf(io, directory, identities);
  // One per recording: a bundle saved by place can name two files for one.
  final found = <Object, AudioToRepair>{};
  for (final MapEntry(key: file, value: identity) in identities.entries) {
    final problem = problems[file];
    if (problem == null) continue;
    final before = found[identity ?? file];
    found[identity ?? file] = AudioToRepair(
      problem: before?.problem ?? problem,
      identity: identity,
      files: [...?before?.files, file],
      places: [...?before?.places, ...places[file]!],
    );
  }
  return [...found.values];
}

Future<Map<String, AudioProblem>> _problemsOf(
  StorageIo io,
  String directory,
  Map<String, SessionAudioIdentity?> files,
) async {
  // The longest first, each to the checker with the least to read.
  final byLength = files.entries.toList()
    ..sort((a, b) => _bytes(b.value).compareTo(_bytes(a.value)));
  final shares = [
    for (var i = 0; i < _checkers; i++) <String, SessionAudioIdentity?>{},
  ];
  final loads = List.filled(_checkers, 0);
  for (final MapEntry(:key, :value) in byLength) {
    var least = 0;
    for (var i = 1; i < _checkers; i++) {
      if (loads[i] < loads[least]) least = i;
    }
    shares[least][key] = value;
    loads[least] += _bytes(value) + 1;
  }
  final results = await Future.wait([
    for (final share in shares)
      if (share.isNotEmpty) _checkShare(io, directory, share),
  ]);
  return {for (final result in results) ...result};
}

int _bytes(SessionAudioIdentity? identity) =>
    identity == null ? 0 : dataBytesOf(identity);

// On its own, so the isolate's closure captures nothing else.
Future<Map<String, AudioProblem>> _checkShare(
  StorageIo io,
  String directory,
  Map<String, SessionAudioIdentity?> files,
) => Isolate.run(
  () => {
    for (final MapEntry(key: file, value: identity) in files.entries)
      file: ?(identity == null
          ? (File('$directory/$file').existsSync()
                ? null
                : AudioProblem.missing)
          : audioProblemOf(io, '$directory/$file', identity)),
  },
);

/// A file in a bundle under one of the roots searched.
typedef CopyFound = ({String path, String bundle, String root});

/// The intact copies of [identity] in the bundles under each of [roots], at
/// most one per bundle, in the order of [roots]. A file counts by what it
/// holds, never by its name; the name only says where to look first. Reads
/// files whole, off the UI isolate, and asks [stopped] before each: once it
/// says so, the search ends with what it has.
Future<List<CopyFound>> copiesOf(
  StorageIo io,
  SessionAudioIdentity identity,
  List<String> roots, {
  required bool Function() stopped,
}) async {
  final (:named, :others) = await _candidates(identity, roots);
  Future<List<CopyFound>> intact(List<CopyFound> candidates) async {
    final found = <String, CopyFound>{};
    for (final copy in candidates) {
      if (found.containsKey(copy.bundle)) continue;
      if (stopped()) break;
      if (await holdsAudio(io, copy.path, identity)) found[copy.bundle] = copy;
    }
    return [...found.values];
  }

  // Files of the right length under other names are many in a session of equal
  // loops, and each has to be read: only when none is found by name.
  final byName = await intact(named);
  return byName.isEmpty ? await intact(others) : byName;
}

/// The files under [roots] as long as [identity], those called by its digest
/// apart.
Future<({List<CopyFound> named, List<CopyFound> others})> _candidates(
  SessionAudioIdentity identity,
  List<String> roots,
) => Isolate.run(() {
  final hex = identity.audioId.substring('sha256:'.length);
  final length = WavCodec.headerBytes + dataBytesOf(identity);
  final named = <CopyFound>[];
  final others = <CopyFound>[];
  for (final root in roots) {
    for (final path in _wavsUnder(root)) {
      try {
        if (File(path).lengthSync() != length) continue;
      } on FileSystemException {
        continue;
      }
      final copy = (path: path, bundle: _bundleOf(root, path), root: root);
      (path.contains(hex) ? named : others).add(copy);
    }
  }
  return (named: named, others: others);
});

/// The WAVs in [directory] and below it, leaving out what cannot be read.
List<String> _wavsUnder(String directory) {
  final List<FileSystemEntity> entries;
  try {
    entries = Directory(directory).listSync(followLinks: false);
  } on FileSystemException {
    return const [];
  }
  entries.sort((a, b) => a.path.compareTo(b.path));
  return [
    for (final entity in entries)
      if (entity is Directory)
        ..._wavsUnder(entity.path)
      else if (entity is File && entity.path.endsWith('.wav'))
        entity.path,
  ];
}

/// The directory of the bundle under [root] that holds the file [path]: the
/// deepest one with a manifest, or the first below [root].
String _bundleOf(String root, String path) {
  var dir = File(path).parent;
  while (dir.path.length > root.length) {
    if (File('${dir.path}/${Session.manifestName}').existsSync()) {
      return dir.path;
    }
    dir = dir.parent;
  }
  final first = path.substring(root.length + 1).split('/').first;
  return '$root/$first';
}
