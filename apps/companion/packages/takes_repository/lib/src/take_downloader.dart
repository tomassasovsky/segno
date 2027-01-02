import 'dart:async';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:takes_repository/src/local_take.dart';
import 'package:takes_repository/src/take_download.dart';
import 'package:takes_repository/src/take_file_names.dart';
import 'package:takes_repository/src/take_pictures.dart';
import 'package:takes_repository/src/take_record.dart';
import 'package:takes_repository/src/take_store.dart';

/// Which files of a take to get.
class TakeOrder {
  /// Creates a [TakeOrder] for [files], or for the dry stems of the track at
  /// [channel].
  const new({
    required this.takeId,
    required this.name,
    required this.at,
    this.files,
    this.channel,
  });

  /// Reads a [TakeOrder], or null when something of it is missing.
  static TakeOrder? fromJson(Map<String, Object?> json) => switch (json) {
    {'takeId': final String takeId, 'name': final String name} => TakeOrder(
      takeId: takeId,
      name: name,
      at: switch (json['at']) {
        final String at => DateTime.tryParse(at),
        _ => null,
      },
      files: TakeFiles.values.asNameMap()[json['files']],
      channel: switch (json['channel']) {
        final int channel => channel,
        _ => null,
      },
    ),
    _ => null,
  };

  /// The take.
  final String takeId;

  /// The name it has now.
  final String name;

  /// When it was recorded.
  final DateTime? at;

  /// Which files, or null for the dry stems of [channel].
  final TakeFiles? files;

  /// The track whose dry stems to get.
  final int? channel;

  /// Those of [listed] that this order is for. Without stems there is nothing
  /// to balance, and the mix is all there is to have. The dry stems of the
  /// channels in [dry] belong to every track of a take that had them.
  List<TakeFileInfo> of(List<TakeFileInfo> listed, {required Set<int> dry}) {
    if (channel != null) {
      return [
        for (final file in listed)
          if (TakeFileNames.dryChannelOf(file.name) == channel) file,
      ];
    }
    final everyTrack = bringsTracks(listed);
    final heard = {
      for (final file in listed) ?TakeFileNames.heardChannelOf(file.name),
    };
    // One track or input as it was heard. The lanes of a track with a file of
    // its own are in that.
    bool isOneSound(String name) =>
        TakeFileNames.inputOf(name) != null ||
        TakeFileNames.heardChannelOf(name) != null ||
        switch (TakeFileNames.wetChannelOf(name)) {
          final channel? => !heard.contains(channel),
          null => false,
        };
    return [
      for (final file in listed)
        if (TakeFileNames.isMix(file.name) ||
            everyTrack &&
                (isOneSound(file.name) ||
                    dry.contains(TakeFileNames.dryChannelOf(file.name))))
          file,
    ];
  }

  /// Whether this order brings every track: the console has finished the stems
  /// of the take it [listed].
  bool bringsTracks(List<TakeFileInfo> listed) =>
      files == TakeFiles.everyTrack &&
      listed.any((file) => file.name == TakeFileNames.stemIndex);

  /// The JSON that [TakeOrder.fromJson] reads.
  Map<String, Object?> toJson() => {
    'takeId': takeId,
    'name': name,
    'at': ?at?.toIso8601String(),
    'files': ?files?.name,
    'channel': ?channel,
  };
}

/// Gets the files of one take at a time.
class TakeDownloader {
  /// Creates a [TakeDownloader].
  new({required this._link, required this._store, required this._pictures});

  /// How long it waits for a console that records before it asks again.
  static const _again = Duration(seconds: 5);

  /// How often it lists the files of a take that changes while it comes, before
  /// it waits. The console makes one listening copy of a take, so twice should
  /// do.
  static const _lists = 3;

  final ConsoleLinkClient _link;
  final TakeStore _store;
  final TakePictures _pictures;
  final StreamController<TakeDownload?> _changes = StreamController.broadcast(
    sync: true,
  );

  TakeOrder? _order;
  TakeDownload? _download;

  // Counts what starts and stops: whoever finds another number was replaced.
  int _run = 0;
  Future<void> Function()? _cancel;

  // What the app left behind when it was closed waits like any other.
  late final Future<void> _loaded = _load();

  /// [TakeDownload], and again as it goes on.
  Stream<TakeDownload?> get download => Stream.multi((listener) async {
    await _loaded;
    listener.add(_download);
    final changes = _changes.stream.listen(listener.add);
    listener.onCancel = changes.cancel;
  });

  /// Gets the files of [order] in place of another one.
  Future<void> get(TakeOrder order, ConsoleAccess access) async {
    final run = await _end();
    if (run != _run) return;
    _order = order;
    _show(bytes: 0, total: 0);
    await _store.setDownload(order.toJson());
    await _go(order, access, run);
  }

  /// Goes on with the order that waits.
  Future<void> resume(ConsoleAccess access) async {
    await _loaded;
    final order = _order;
    if (order == null) return;
    final run = await _end();
    if (run == _run) await _go(order, access, run);
  }

  /// Ends the order. What came stays.
  Future<void> stop() async {
    if (await _end() != _run) return;
    await _forget();
  }

  Future<void> _load() async {
    final json = await _store.download;
    if (json == null) return;
    if (TakeOrder.fromJson(json) case final order?) {
      _order = order;
      _show(bytes: 0, total: 0, halt: DownloadHalt.console);
    }
  }

  Future<int> _end() async {
    final run = ++_run;
    await _loaded;
    await _cancel?.call();
    return run;
  }

  Future<void> _forget() async {
    _order = null;
    _download = null;
    _changes.add(null);
    await _store.setDownload(null);
  }

  Future<void> _go(TakeOrder order, ConsoleAccess access, int run) async {
    while (run == _run) {
      final halt = await _fetch(order, access, run);
      if (run != _run) return;
      if (halt == null) {
        await _forget();
        // The one that was here went with the mix it was of.
        await _pictures.of(order.takeId, access: access);
        return;
      }
      _show(bytes: _download!.bytes, total: _download!.total, halt: halt);
      if (halt != DownloadHalt.recording) return;
      await _pause();
    }
  }

  /// Gets what is not here, and says why when it cannot.
  Future<DownloadHalt?> _fetch(
    TakeOrder order,
    ConsoleAccess access,
    int run,
  ) async {
    try {
      for (var lists = 1; ; lists++) {
        try {
          await _bring(order, access, run);
          return null;
        } on FileChanged {
          if (lists == _lists) rethrow;
        }
      }
    } on LinkException catch (e) {
      return switch (e) {
        TakeRunning() => DownloadHalt.recording,
        NoSpace() => DownloadHalt.space,
        NotFound() => DownloadHalt.gone,
        _ => DownloadHalt.console,
      };
    } on DocumentStoreException {
      return DownloadHalt.space;
    } on FileSystemException {
      return DownloadHalt.space;
    }
  }

  /// Lists the files, and gets those that are not here as they are listed.
  ///
  /// Throws: a [FileChanged] when one is not any more. A new list then has
  /// every file of the mix in the same version.
  Future<void> _bring(TakeOrder order, ConsoleAccess access, int run) async {
    final reply = await _link.takeFiles(access, order.takeId);
    final record = await _store.record(order.takeId);
    final files = order.of(reply.files, dry: record.content?.dry ?? const {});
    final folder = await _store.folderOf(order.takeId);
    final total = _bytesOf(files);
    var bytes = 0;
    for (final file in files) {
      final isHere = await _store.has(order.takeId, file);
      final to = '$folder/${file.name}';
      if (!isHere) await File(to).parent.create(recursive: true);
      if (run != _run) return;
      if (!isHere) {
        await _receive(
          _link.download(access, takeId: order.takeId, file: file, to: to),
          (here) => _show(bytes: bytes + here, total: total),
        );
        if (run != _run) return;
        if (TakeFileNames.isMixAudio(file.name)) {
          await _pictures.drop(order.takeId);
        }
        await _store.change(order.takeId, (record) => record.withFile(file));
      }
      bytes += file.bytes;
    }
    if (run != _run) return;
    await _store.change(
      order.takeId,
      (record) => _finished(record, order, reply, files),
    );
  }

  TakeRecord _finished(
    TakeRecord record,
    TakeOrder order,
    TakeFilesReply reply,
    List<TakeFileInfo> files,
  ) {
    final content = record.content;
    if (order.channel case final channel?) {
      return files.isEmpty || content == null
          ? record
          : record.copyWith(content: content.withDry(channel));
    }
    final bringsTracks = order.bringsTracks(reply.files);
    final everyTrack = content?.files == TakeFiles.everyTrack || bringsTracks;
    final names = {for (final file in files) file.name};
    return record.copyWith(
      // One that the console does not have any more would be missing forever.
      files: bringsTracks
          ? {
              for (final MapEntry(:key, :value) in record.files.entries)
                if (names.contains(key)) key: value,
            }
          : null,
      content: TakeContent(
        files: everyTrack ? TakeFiles.everyTrack : TakeFiles.mix,
        name: order.name,
        at: order.at,
        sampleRate: reply.sampleRate,
        frames: TakeFileNames.framesOf(reply.files),
        dry: bringsTracks
            ? {...names.map(TakeFileNames.dryChannelOf).nonNulls}
            : content?.dry ?? const {},
      ),
    );
  }

  /// Hears [bytes] to its end, or until somebody ends the download.
  Future<void> _receive(
    Stream<int> bytes,
    void Function(int bytes) onBytes,
  ) async {
    final done = Completer<void>();
    final hearing = bytes.listen(
      onBytes,
      onError: done.completeError,
      onDone: done.complete,
      cancelOnError: true,
    );
    _cancel = () async {
      await hearing.cancel();
      if (!done.isCompleted) done.complete();
    };
    try {
      await done.future;
    } finally {
      _cancel = null;
    }
  }

  /// Waits a moment, or until somebody ends the download.
  Future<void> _pause() async {
    final done = Completer<void>();
    final timer = Timer(_again, done.complete);
    _cancel = () async {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    };
    await done.future;
    _cancel = null;
  }

  void _show({required int bytes, required int total, DownloadHalt? halt}) =>
      _changes.add(
        _download = TakeDownload(
          takeId: _order!.takeId,
          files: _order!.files,
          bytes: bytes,
          total: total,
          halt: halt,
        ),
      );
}

/// The size of all [files].
int _bytesOf(Iterable<TakeFileInfo> files) =>
    files.fold(0, (bytes, file) => bytes + file.bytes);
