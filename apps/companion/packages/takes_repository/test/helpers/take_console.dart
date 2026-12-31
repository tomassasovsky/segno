import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_link_client/testing.dart';

/// A console whose takes all have the files of one, in [folder].
class TakeConsole extends FakeConsoleLinkClient {
  new _(this.folder);

  /// Creates a [TakeConsole] that writes its take at [path]: 6.75 seconds, with
  /// a second part of the mix from 4.25125 on. With [bassHasPedals] the second
  /// track had pedals of the whole track.
  static Future<TakeConsole> at(
    String path, {
    bool bassHasPedals = false,
  }) async {
    final folder = await Directory(path).create();
    await writePretendTake(folder, bassHasPedals ? _pedals : _take);
    return TakeConsole._(folder);
  }

  static const _take = PretendTake(
    id: '5e60a7e0000000000000000000000002',
    name: 'perf-20261220-203000',
    at: '2026-12-20T20:30:00.000Z',
    bpm: 120,
    loops: 2,
    tracks: [
      PretendTrack('Drums', loops: {0, 1}),
      PretendTrack('Bass', loops: {1}, pan: -0.25),
    ],
    sampleRate: 800,
  );

  static final _pedals = PretendTake(
    id: _take.id,
    name: _take.name,
    at: _take.at,
    bpm: _take.bpm,
    loops: _take.loops,
    tracks: [
      _take.tracks.first,
      const PretendTrack('Bass', loops: {1}, pan: -0.25, hasPedals: true),
    ],
    sampleRate: _take.sampleRate,
  );

  /// Where the console has the take.
  final Directory folder;

  /// Names in the take that the console lists and that are not its files.
  final List<String> strangers = [];

  /// Names of files that it does not have yet.
  final Set<String> coming = {};

  /// The tag of a file that is not the first one.
  final Map<String, String> tags = {};

  /// What the download of a file ends with, by name, after half of it.
  final Map<String, LinkException> failures = {};

  /// Runs when a file is asked for, before the console answers.
  void Function(String name)? onAsked;

  /// Every byte of the pictures it gives.
  int peak = 0;

  /// The files whose download stops coming after half of it, without an end.
  final Set<String> stuck = {};

  /// The files it was asked for, in order, and with which access.
  final List<({String name, ConsoleAccess access})> asked = [];

  /// The downloads that somebody ended before they were over.
  final List<String> ended = [];

  /// The names of [asked].
  List<String> get names => [for (final file in asked) file.name];

  @override
  List<TakeFileInfo> get files => [
    for (final file
        in folder.listSync(recursive: true).whereType<File>().toList()
          ..sort((a, b) => a.path.compareTo(b.path)))
      if (file.path.substring(folder.path.length + 1) case final name
          when !coming.any(name.startsWith))
        TakeFileInfo(
          name: name,
          bytes: file.lengthSync(),
          etag: tags[name] ?? 'first',
          // A part has 84 bytes before its samples, of two channels.
          frames: name.startsWith('stems') || !name.endsWith('.wav')
              ? null
              : (file.lengthSync() - 84) ~/ 8,
        ),
    for (final name in strangers)
      TakeFileInfo(name: name, bytes: 1, etag: 'first'),
  ];

  @override
  Future<TakeFilesReply> takeFiles(ConsoleAccess access, String takeId) async {
    await super.takeFiles(access, takeId);
    return TakeFilesReply(files: files, sampleRate: _take.sampleRate);
  }

  @override
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId) async {
    final peaks = await super.takePeaks(access, takeId);
    return peaks..fillRange(0, peaks.length, peak);
  }

  @override
  Stream<int> download(
    ConsoleAccess access, {
    required String takeId,
    required TakeFileInfo file,
    required String to,
  }) {
    asked.add((name: file.name, access: access));
    onAsked?.call(file.name);
    late final StreamController<int> bytes;
    bytes = StreamController(
      onListen: () async {
        if (file.etag != (tags[file.name] ?? 'first')) {
          bytes.addError(const FileChanged());
          return await bytes.close();
        }
        bytes.add(file.bytes ~/ 2);
        if (stuck.contains(file.name)) return;
        final failure = refusal ?? failures[file.name];
        if (failure != null) {
          bytes.addError(failure);
        } else {
          await File('${folder.path}/${file.name}').copy(to);
          bytes.add(file.bytes);
        }
        await bytes.close();
      },
      onCancel: () {
        if (!bytes.isClosed) ended.add(file.name);
      },
    );
    return bytes.stream;
  }
}
