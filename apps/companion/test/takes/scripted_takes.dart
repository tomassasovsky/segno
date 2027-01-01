import 'dart:async';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../edit/scripted_edits.dart' show ScriptedRemade;
import '../playing/scripted_console.dart';

/// A console that gives the files of its takes.
class TakesConsole extends ScriptedConsole {
  new([List<TakeItem>? takes]) {
    transport(playing: false);
    rig();
    if (takes != null) list(takes);
  }

  @override
  ConsoleAccess? access = const ConsoleAccess(
    address: ConsoleAddress('192.168.1.20', 7346),
    consoleId: 'console-1',
    token: 'token',
  );

  @override
  Stream<CommandReason> get refusals => const Stream.empty();

  void list(List<TakeItem> takes) => say(StateKeys.takes, TakesInfo(takes));
}

/// A [TakesRepository] that says what a test lets it say, and remembers what it
/// was asked.
class ScriptedTakes extends Mock implements TakesRepository {
  List<LocalTake> _local = const [];
  TakeDownload? _download;
  final StreamController<List<LocalTake>> _locals =
      StreamController.broadcast();
  final StreamController<TakeDownload?> _downloads =
      StreamController.broadcast();
  final StreamController<Duration?> _positions = StreamController.broadcast(
    sync: true,
  );

  /// What was called, such as `listen take 0:00:00.000000`.
  final List<String> calls = [];

  /// What the console answers.
  Uint8List? picture;
  int? bytes;

  /// What listening fails with.
  TakePlayerException? unplayable;

  bool _plays = false;

  @override
  Stream<List<LocalTake>> get local => _after(() => _local, _locals);

  @override
  Stream<TakeDownload?> get download => _after(() => _download, _downloads);

  static Stream<T> _after<T>(T Function() now, StreamController<T> changes) =>
      Stream.multi((listener) {
        listener
          ..add(now())
          ..onCancel = changes.stream.listen(listener.add).cancel;
      });

  @override
  Stream<Duration?> get position => _positions.stream;

  void keep(List<LocalTake> takes) => _locals.add(_local = takes);

  void come(TakeDownload? download) => _downloads.add(_download = download);

  void hear(Duration? position) => _positions.add(position);

  /// What a [picture] waits for.
  Future<void> Function() onPeaks = () async {};

  @override
  Future<Uint8List?> peaks(
    String takeId, {
    required ConsoleAccess? access,
  }) async {
    calls.add('peaks $takeId');
    await onPeaks();
    return picture;
  }

  @override
  Future<int?> bytesOf(
    String takeId, {
    required ConsoleAccess access,
    required TakeFiles files,
  }) async => bytes;

  @override
  Future<void> get(
    String takeId, {
    required ConsoleAccess access,
    required TakeFiles files,
    required String name,
    required DateTime? at,
  }) async => calls.add('get $takeId ${files.name} $name');

  @override
  Future<void> resume(ConsoleAccess access) async =>
      calls.add('resume ${access.address.host}');

  @override
  Future<void> stopDownload() async {
    calls.add('stopDownload');
    come(null);
  }

  // As the real one: what plays ends at once, and says so.
  @override
  Future<void> pause() async {
    calls.add('pause');
    if (_plays) hear(null);
    _plays = false;
  }

  @override
  Future<void> listen(String takeId, {Duration from = Duration.zero}) async {
    calls.add('listen $takeId ${from.inSeconds}');
    if (unplayable case final exception?) throw exception;
    _plays = true;
  }

  /// The path of each file that was shared, and what sharing fails with.
  final List<String> shared = [];
  ShareException? noMenu;

  /// What the share menu waits for.
  Future<void> Function() onShare = () async {};

  @override
  Future<void> setTrim(String takeId, TakeStretch stretch) async {
    calls.add('setTrim $takeId ${stretch.from} ${stretch.to}');
    if (_plays) hear(null);
    _plays = false;
    _change(takeId, trim: stretch);
  }

  @override
  Future<void> setBalance(String takeId, TakeBalance balance) async {
    calls.add('setBalance $takeId');
    _change(takeId, balance: balance);
  }

  TakeBalance balanceOf(String takeId) =>
      _local.firstWhere((take) => take.id == takeId).balance;

  void _change(String takeId, {TakeStretch? trim, TakeBalance? balance}) {
    keep([
      for (final take in _local)
        if (take.id == takeId)
          LocalTake(
            id: take.id,
            folder: take.folder,
            trim: trim ?? take.trim,
            balance: balance ?? take.balance,
            kept: take.kept,
          )
        else
          take,
    ]);
  }

  /// What the console says to other pedals. Null is that it does not answer.
  TakeBoard? board;

  /// Whether the console does not do what it is asked.
  bool isRefused = false;

  /// The new sounds that were asked for, in order.
  final List<ScriptedRemade> fetches = [];

  @override
  Future<TakeBoard?> changePedals(
    String takeId, {
    required ConsoleAccess access,
    required String track,
    required Map<String, List<TakePedal>> chains,
    required String language,
  }) async {
    calls.add('changePedals $track');
    if (isRefused) throw const PedalsRefusedException();
    return board;
  }

  @override
  RemadeFetch fetchRemade(
    String takeId, {
    required ConsoleAccess? access,
    required String track,
    required String name,
    required int frame,
  }) {
    final fetch = ScriptedRemade(track: track, name: name, frame: frame);
    fetches.add(fetch);
    return fetch;
  }

  @override
  Future<String> sendFolder() async => '/send';

  @override
  Future<void> share(List<String> paths) async {
    if (noMenu case final exception?) throw exception;
    shared.addAll(paths);
    await onShare();
  }

  @override
  Future<void> setKept(String takeId, {required bool kept}) async =>
      calls.add('setKept $takeId $kept');
}

TakeItem item(
  String id, {
  String? name,
  DateTime? at,
  double seconds = 130,
  StemsStatus stems = StemsStatus.ready,
}) => TakeItem(
  id: id,
  name: name ?? 'Take $id',
  at: at,
  seconds: seconds,
  stems: stems,
  bytes: 415000000,
);

LocalTake localTake(
  String id, {
  TakeFiles? files = TakeFiles.mix,
  DateTime? at,
  TakeStretch? trim,
  TakeBalance balance = const TakeBalance(),
  bool kept = false,
}) => LocalTake(
  id: id,
  trim: trim,
  balance: balance,
  kept: kept,
  folder: files == null
      ? null
      : TakeFolder(
          path: '/takes/$id',
          files: files,
          name: 'Local $id',
          at: at,
          sampleRate: 48000,
          frames: 48000 * 130,
        ),
);

TakeDownload comingTake(
  String id, {
  DownloadHalt? halt,
  int bytes = 12000000,
  int total = 92000000,
  TakeFiles files = TakeFiles.mix,
}) => TakeDownload(
  takeId: id,
  files: files,
  bytes: bytes,
  total: total,
  halt: halt,
);
