import 'dart:async';
import 'dart:developer';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/src/console_address.dart';
import 'package:console_link_client/src/console_link_client.dart';
import 'package:console_link_client/src/link_exception.dart';
import 'package:console_link_client/src/part_file.dart';
import 'package:console_link_client/src/pretend_console.dart';
import 'package:console_link_client/src/pretend_console_link.dart';
import 'package:console_link_client/src/pretend_take_pedals.dart';
import 'package:console_link_client/src/pretend_takes.dart';

/// How much of a file comes at once, as from the real console.
const int _chunk = 64 * 1024;

/// A [ConsoleLinkClient] that plays a console on this device, to try the app
/// without one. It answers at [ConsoleAddress.pretend], pairs with every code
/// and keeps its state from one link to the next.
///
/// A test makes it slow with [delay], still with [silent], and lets it refuse
/// with [refusal] and [answer]. With [act] somebody at the console does
/// something.
class PretendConsoleLinkClient implements ConsoleLinkClient {
  /// Creates a [PretendConsoleLinkClient]. Its time is [now], in µs.
  new({this.delay = Duration.zero, int Function()? now})
    : _now = now ?? (() => Timeline.now);

  final int Function() _now;
  late final PretendConsole _console = PretendConsole(
    startedAt: _now(),
    takes: kPretendTakeList,
  );
  late final String _boot = 'boot-${_now()}';
  final PretendTakeFiles _takes = PretendTakeFiles();
  late final PretendTakePedals _pedals = PretendTakePedals(now: _now);
  PretendConsoleLink? _link;
  bool _silent = false;

  /// How long a message and an answer take on their way.
  Duration delay;

  /// What every call fails with until it is null again. An open link stays.
  LinkException? refusal;

  /// What the console says to every command, without doing it, until it is null
  /// again.
  CommandAnswer? answer;

  /// Whether the console neither hears nor says anything, on a link that stays
  /// open. Calls find no console meanwhile.
  bool get silent => _silent;

  set silent(bool silent) {
    _silent = silent;
    _link?.hold(silent: silent);
  }

  /// Somebody at the console does [command].
  CommandAnswer act(Command command) {
    final answer = _console.run(command, now: _now());
    if (_link case final link? when !link.ended) {
      link.changed();
    } else {
      _console.finishLoading();
    }
    return answer;
  }

  /// The console ends the open link as [how] says.
  void endLink([LinkEnd how = const LinkEnd()]) => _link?.end(how);

  Future<T> _answer<T>(FutureOr<T> Function() answer) async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (silent) throw const NoConsole();
    if (refusal case final refusal?) throw refusal;
    return await answer();
  }

  @override
  Future<FromConsole<HelloReply>> hello(ConsoleAddress address) => _answer(
    () => const (
      consoleId: kPretendConsoleId,
      reply: HelloReply(consoleName: kPretendConsoleName, pairing: true),
    ),
  );

  @override
  Future<FromConsole<PairAccepted>> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  }) => _answer(
    () => (
      consoleId: kPretendConsoleId,
      reply: PairAccepted(
        consoleName: kPretendConsoleName,
        deviceId: installId,
        token: 'pretend',
      ),
    ),
  );

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) => _answer(() {
    // The same device again.
    endLink(const LinkEnd(reason: ByeReason.replaced));
    _console.forgetChanges();
    final link = _link = PretendConsoleLink(
      _console,
      delay: () => delay,
      now: _now,
      answer: () => answer,
      boot: _boot,
    )..send(hello);
    return link;
  });

  @override
  Future<TakeFilesReply> takeFiles(ConsoleAccess access, String takeId) =>
      _answer(() async {
        final files = await _takes.of(takeId);
        return TakeFilesReply(
          files: [
            for (final MapEntry(key: name, value: bytes) in files.entries)
              pretendFileInfo(name, bytes),
          ],
          sampleRate: kPretendTakes
              .firstWhere((take) => take.id == takeId)
              .sampleRate,
        );
      });

  @override
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId) =>
      _answer(() async => pretendPeaks(await _takes.of(takeId)));

  @override
  Stream<int> download(
    ConsoleAccess access, {
    required String takeId,
    required TakeFileInfo file,
    required String to,
  }) => downloadPart(
    to: to,
    ask: (found) => _answer(() async {
      final bytes = (await _takes.of(takeId))[file.name];
      if (bytes == null) throw const NotFound();
      final etag = pretendFileInfo(file.name, bytes).etag;
      final from = found?.etag == etag ? found!.bytes : 0;
      return (
        etag: etag,
        from: from,
        total: bytes.length,
        bytes: _chunksOf(bytes, from),
      );
    }),
    stop: () {},
  );

  @override
  Future<TakePedalsReply> takePedals(
    ConsoleAccess access,
    String takeId, {
    required String language,
  }) => _answer(() => _pedals.of(takeId, language: language));

  @override
  Future<TakeBoard> setTakePedals(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required PedalsAsk ask,
    required String language,
  }) => _answer(() => _pedals.change(takeId, track, ask, language: language));

  @override
  Future<RemadeReply> remade(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
  }) => _answer(() => _pedals.remade(takeId, track, name));

  @override
  Stream<List<int>> remadePiece(
    ConsoleAccess access,
    String takeId, {
    required String track,
    required String name,
    required int piece,
  }) async* {
    yield* _chunksOf(
      await _answer(() => _pedals.piece(takeId, track, name, piece)),
      0,
    );
  }

  /// The rest of a file or of a piece. Each chunk is an answer of its own, so
  /// that the link can fail in between.
  Stream<List<int>> _chunksOf(Uint8List bytes, int from) async* {
    for (var at = from; at < bytes.length; at += _chunk) {
      yield await _answer(
        () => Uint8List.sublistView(
          bytes,
          at,
          math.min(at + _chunk, bytes.length),
        ),
      );
    }
  }
}
