import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_link_client/testing.dart';

/// A console whose takes all have the files of one, in [folder].
class TakeConsole extends FakeConsoleLinkClient {
  new _(this.folder, this._take);

  /// Creates a [TakeConsole] that writes its take at [path]: 6.75 seconds, with
  /// a second part of the mix from 4.25125 on. Each more of the [loops] makes
  /// it 2 seconds longer. With [bassHasPedals] the second track had pedals of
  /// the whole track.
  static Future<TakeConsole> at(
    String path, {
    int loops = 2,
    bool bassHasPedals = false,
  }) async {
    final folder = await Directory(path).create();
    final take = _takeOf(loops, bassHasPedals: bassHasPedals);
    await writePretendTake(folder, take);
    return TakeConsole._(folder, take);
  }

  static PretendTake _takeOf(int loops, {required bool bassHasPedals}) =>
      PretendTake(
        id: '5e60a7e0000000000000000000000002',
        name: 'perf-20261220-203000',
        at: '2026-12-20T20:30:00.000Z',
        bpm: 120,
        loops: loops,
        tracks: [
          const PretendTrack('Drums', loops: {0, 1}),
          PretendTrack(
            'Bass',
            loops: const {1},
            pan: -0.25,
            hasPedals: bassHasPedals,
          ),
        ],
        sampleRate: 800,
      );

  final PretendTake _take;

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

  /// How its remade sound is, each time it is asked: a [RemadeReply] or a
  /// [LinkException]. The last one stays.
  late List<Object> remades = [remadeAt(_take.frames)];

  /// The track and the name of the remade sound, for each time that was asked.
  final List<String> remadesAsked = [];

  /// The pieces it was asked for, in order.
  final List<int> pieces = [];

  /// What a piece ends with after half of it, once for each in the list.
  final Map<int, List<LinkException>> pieceFailures = {};

  /// The pieces that stop coming after half of them, without an end.
  final Set<int> stuckPieces = {};

  /// The pieces that have an end after half of them, as if they were whole.
  final Set<int> shortPieces = {};

  /// Runs when a piece is asked for, before the console answers.
  void Function(int piece)? onPiece;

  /// How many pieces are being sent now, and how many were at once.
  int _sending = 0;
  int mostAtOnce = 0;

  /// The pieces that somebody ended before they were over.
  final List<int> piecesEnded = [];

  /// The reply when [frames] of the remade sound are ready.
  RemadeReply remadeAt(int frames) => RemadeReply(
    frames == _take.frames ? .ready : .making,
    frames: frames,
    total: _take.frames,
    sampleRate: _take.sampleRate,
  );

  /// The samples of [piece]: each frame has its place in the take on the left,
  /// and the same below zero on the right.
  Uint8List bytesOfPiece(int piece) {
    final length = kRemadePieceSeconds * _take.sampleRate;
    final from = piece * length;
    final to = math.min(from + length, _take.frames);
    return Uint8List.sublistView(
      Float32List.fromList([
        for (var frame = from; frame < to; frame++) ...[
          frame / _take.frames,
          -frame / _take.frames,
        ],
      ]),
    );
  }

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
  Future<RemadeReply> remade(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
  }) async {
    await super.remade(access, takeId, track: track, name: name);
    remadesAsked.add('$track/$name');
    return switch (remades.length > 1 ? remades.removeAt(0) : remades.single) {
      final RemadeReply reply => reply,
      final other => throw other as LinkException,
    };
  }

  @override
  Stream<List<int>> remadePiece(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
    required int piece,
  }) {
    pieces.add(piece);
    onPiece?.call(piece);
    late final StreamController<List<int>> bytes;
    bytes = StreamController(
      onListen: () async {
        mostAtOnce = math.max(mostAtOnce, ++_sending);
        final all = bytesOfPiece(piece);
        final half = all.length ~/ 2;
        bytes.add(all.sublist(0, half));
        if (stuckPieces.contains(piece)) return;
        final failures = pieceFailures[piece] ?? const [];
        if (failures.isNotEmpty) {
          bytes.addError(failures.removeAt(0));
        } else if (!shortPieces.contains(piece)) {
          bytes.add(all.sublist(half));
        }
        // The next one can only begin once this one is over.
        await Future<void>.delayed(Duration.zero);
        _sending--;
        await bytes.close();
      },
      onCancel: () {
        if (!bytes.isClosed) piecesEnded.add(piece);
      },
    );
    return bytes.stream;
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
