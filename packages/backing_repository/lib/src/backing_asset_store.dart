import 'dart:convert';
import 'dart:io';

import 'package:backing_repository/src/engine_contract.dart';
import 'package:backing_repository/src/models/backing_asset.dart';
import 'package:backing_repository/src/models/backing_failure.dart';
import 'package:segno_engine/segno_engine.dart';

/// Copies [sourcePath] to [relativePath] under the Internal root and returns
/// the path written: `StorageRepository.copyFile` to Internal in production
/// (`.part`, fsync, rename; nothing left behind on failure). Throws on any
/// failure.
typedef BackingCopier = Future<String> Function(
  String sourcePath,
  String relativePath,
);

/// The SHA-256 of the file at a path as 64 lower-case hex digits, or null
/// when it cannot be read (`StorageIo.digestFile`).
typedef BackingDigester = Future<String?> Function(String path);

/// Makes a directory's entries durable (`StorageIo.syncDirectory`).
typedef BackingDirSync = void Function(String path);

/// The managed `Backing tracks` store (plan D7): content-addressed internal
/// copies, validated at import by a probe that keeps no samples.
///
/// Layout: `<root>/Backing tracks/<16 hex>/<original name>` plus `info.json`
/// (`digest`, `name`, `sourceRate`, `sourceChannels`, `sourceFrames`,
/// `peaks`, and `importedAt` for a file from a drive). The directory name is
/// the digest's first 16 hex digits; the identity is the full digest, which
/// `info.json` carries and [resolve] checks against the bytes before a load.
class BackingAssetStore {
  /// Creates a [BackingAssetStore] under [_root] (the exports root).
  new({
    required this._root,
    required this._decoder,
    required this._copier,
    required BackingDigester digester,
    required BackingDirSync syncDirectory,
    // ignore: prefer_initializing_formals, public names for private fields
  }) : _digester = digester,
       _sync = syncDirectory;

  /// The store's directory name under the root.
  static const String folder = 'Backing tracks';

  /// The longest file the decoder takes (`LE_BACKING_MAX_SECONDS`).
  static const Duration longest = Duration(minutes: 15);

  /// The extensions the decoder reads.
  static const Set<String> playable = {'.wav', '.mp3'};

  final Future<String> Function() _root;
  final AudioDecoder _decoder;
  final BackingCopier _copier;
  final BackingDigester _digester;
  final BackingDirSync _sync;

  Future<Directory> _store() async => Directory('${await _root()}/$folder');

  /// Where a file from a drive is copied before [keep] takes it in: inside
  /// the store, so that taking it in is a rename.
  Future<String> staging() async => '${(await _store()).path}/.staging';

  /// How long the file at [path] is, for a list of files that are not in the
  /// store. Null once [cancelled] says to stop. Throws a [BackingFailure].
  Future<({int frames, int sampleRate})?> measure(
    String path, {
    bool Function()? cancelled,
  }) async {
    try {
      final info = await _decoder.measure(path, cancelled: cancelled);
      return (frames: info.sourceFrames, sampleRate: info.sourceRate);
    } on AudioLoadCancelled {
      return null;
    } on EngineException catch (e) {
      throw BackingFailure(
        BackingFailureReason.fromEngine(e.result.toRepo),
        name: _basename(path),
      );
    }
  }

  /// [buckets] peaks of the file at [path], in the store or not. Null when it
  /// does not read, or once [cancelled] says to stop.
  Future<List<double>?> peaksOf(
    String path, {
    required int buckets,
    bool Function()? cancelled,
  }) async {
    try {
      return (await _decoder.probe(
        path,
        buckets: buckets,
        cancelled: cancelled,
      )).peaks;
    } on EngineException {
      return null;
    } on AudioLoadCancelled {
      return null;
    }
  }

  /// Every asset in the store, available or not, by name.
  Future<List<BackingAsset>> list() async {
    final store = await _store();
    if (!store.existsSync()) return const [];
    final assets = <BackingAsset>[];
    for (final entry in store.listSync()) {
      if (entry is! Directory) continue;
      final id = _basename(entry.path);
      if (!_id.hasMatch(id)) continue;
      final asset = _read(entry);
      if (asset != null) assets.add(asset);
    }
    assets.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return assets;
  }

  /// Imports [sourcePath] as [name] (its own file name by default), reusing
  /// an existing copy of the same bytes.
  ///
  /// Digests the source, copies it in, probes the copy (decoding all of it,
  /// keeping nothing) and checks the copy's digest, then publishes
  /// `info.json` durably. Throws a [BackingFailure]; on any failure nothing
  /// new is left in the store.
  ///
  /// The existing copy is reused only while its own bytes still match; a
  /// damaged one is replaced from the source, so importing the original again
  /// repairs it (review of P4, M1). Imports of the same bytes run one after
  /// the other, never into one directory at once (L4).
  Future<BackingAsset> import(String sourcePath, {String? name}) async {
    final fileName = name ?? _basename(sourcePath);
    final hex = await _digester(sourcePath);
    if (hex == null) {
      throw BackingFailure(BackingFailureReason.missing, name: fileName);
    }
    return await _inTurn(hex, () => _importOne(sourcePath, fileName, hex));
  }

  /// Takes in the file at [stagedPath], copied off a drive into [staging], as
  /// [name], brought in at [importedAt]. The staged file is gone when this
  /// ends, whatever happens.
  ///
  /// As [import] it reuses a copy of the same bytes, which is then marked as
  /// brought in at [importedAt], and leaves nothing new on a failure. Null,
  /// with nothing new either, once [cancelled] says to stop.
  Future<BackingAsset?> keep(
    String stagedPath, {
    required String name,
    required DateTime importedAt,
    bool Function()? cancelled,
  }) async {
    final staged = File(stagedPath);
    try {
      final hex = await _digester(stagedPath);
      if (hex == null) {
        throw BackingFailure(BackingFailureReason.missing, name: name);
      }
      if (cancelled?.call() ?? false) return null;
      return await _inTurn(
        hex,
        () => _importOne(
          stagedPath,
          name,
          hex,
          importedAt: importedAt,
          cancelled: cancelled,
        ),
      );
    } on AudioLoadCancelled {
      return null;
    } finally {
      if (staged.existsSync()) staged.deleteSync();
    }
  }

  /// Runs [work] after what else is being done to the asset [hex].
  Future<BackingAsset> _inTurn(
    String hex,
    Future<BackingAsset> Function() work,
  ) async {
    final previous = _importing[hex] ?? Future<void>.value();
    final run = previous
        .then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .then((_) => work());
    final settled = run.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _importing[hex] = settled;
    try {
      return await run;
    } finally {
      _importing.removeWhere((k, v) => k == hex && identical(v, settled));
    }
  }

  /// In-flight imports by digest, so the same bytes are never copied into
  /// one directory twice at once.
  final Map<String, Future<void>> _importing = {};

  /// Copies [sourcePath] in, or moves it when it was staged, which
  /// [importedAt] says.
  Future<BackingAsset> _importOne(
    String sourcePath,
    String fileName,
    String hex, {
    DateTime? importedAt,
    bool Function()? cancelled,
  }) async {
    final digest = 'sha256:$hex';
    final store = await _store();
    final dir = Directory('${store.path}/${BackingAsset.idOf(digest)}');
    final existing = dir.existsSync() ? _read(dir) : null;
    if (existing != null &&
        existing.digest == digest &&
        existing.available &&
        await _digester(existing.path) == hex) {
      if (importedAt == null) return existing;
      final again = BackingAsset(
        digest: digest,
        name: existing.name,
        path: existing.path,
        sourceRate: existing.sourceRate,
        sourceChannels: existing.sourceChannels,
        sourceFrames: existing.sourceFrames,
        peaks: existing.peaks,
        importedAt: importedAt,
      );
      _publishInfo(dir, again);
      return again;
    }
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    try {
      final path = importedAt == null
          ? await _copyIn(sourcePath, dir, fileName)
          : _moveIn(sourcePath, dir, fileName);
      final probe = await _probe(path, fileName, digest, cancelled);
      if (importedAt == null && await _digester(path) != hex) {
        throw BackingFailure(
          BackingFailureReason.damaged,
          name: fileName,
          digest: digest,
        );
      }
      final asset = BackingAsset(
        digest: digest,
        name: fileName,
        path: path,
        sourceRate: probe.info.sourceRate,
        sourceChannels: probe.info.sourceChannels,
        sourceFrames: probe.info.sourceFrames,
        peaks: probe.peaks,
        // A repaired copy still came from a drive.
        importedAt: importedAt ?? existing?.importedAt,
      );
      _publishInfo(dir, asset);
      _sync(store.path);
      return asset;
    } on Object {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      rethrow;
    }
  }

  /// The asset with [digest], verified against its bytes. Throws a
  /// [BackingFailure]: [BackingFailureReason.missing] when the store has no
  /// such asset or its file is gone, [BackingFailureReason.damaged] when the
  /// bytes no longer match.
  Future<BackingAsset> resolve(String digest, {String name = ''}) async {
    if (!BackingAsset.isDigest(digest)) {
      throw BackingFailure(BackingFailureReason.missing, name: name);
    }
    final dir = Directory(
      '${(await _store()).path}/${BackingAsset.idOf(digest)}',
    );
    final asset = dir.existsSync() ? _read(dir) : null;
    if (asset == null || asset.digest != digest) {
      throw BackingFailure(
        BackingFailureReason.missing,
        name: name,
        digest: digest,
      );
    }
    if (!asset.available) {
      throw BackingFailure(asset.problem!, name: asset.name, digest: digest);
    }
    if ('sha256:${await _digester(asset.path)}' != digest) {
      throw BackingFailure(
        BackingFailureReason.damaged,
        name: asset.name,
        digest: digest,
      );
    }
    return asset;
  }

  Future<String> _copyIn(String source, Directory dir, String name) async {
    try {
      return await _copier(source, '$folder/${_basename(dir.path)}/$name');
    } on Object {
      throw BackingFailure(BackingFailureReason.storage, name: name);
    }
  }

  String _moveIn(String source, Directory dir, String name) {
    try {
      dir.createSync(recursive: true);
      return File(source).renameSync('${dir.path}/$name').path;
    } on FileSystemException {
      throw BackingFailure(BackingFailureReason.storage, name: name);
    }
  }

  Future<AudioProbe> _probe(
    String path,
    String name,
    String digest,
    bool Function()? cancelled,
  ) async {
    try {
      // 512 peaks, the decoder's default.
      return await _decoder.probe(path, cancelled: cancelled);
    } on EngineException catch (e) {
      throw BackingFailure(
        BackingFailureReason.fromEngine(e.result.toRepo),
        name: name,
        digest: digest,
      );
    }
  }

  /// `info.json` written as `.part`, renamed, then the directory synced.
  void _publishInfo(Directory dir, BackingAsset asset) {
    File('${dir.path}/$_info.part')
      ..writeAsStringSync(
        jsonEncode({
          'digest': asset.digest,
          'name': asset.name,
          'sourceRate': asset.sourceRate,
          'sourceChannels': asset.sourceChannels,
          'sourceFrames': asset.sourceFrames,
          'peaks': asset.peaks,
          'importedAt': ?asset.importedAt?.toIso8601String(),
        }),
        flush: true,
      )
      ..renameSync('${dir.path}/$_info');
    _sync(dir.path);
  }

  /// The asset in [dir], or null when the directory holds nothing of ours.
  BackingAsset? _read(Directory dir) {
    final id = _basename(dir.path);
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => !_basename(f.path).startsWith(_info))
        .where((f) => !f.path.endsWith('.part'))
        .toList();
    final audio = files.isEmpty ? null : files.first;
    Map<String, Object?>? info;
    try {
      final decoded = jsonDecode(File('${dir.path}/$_info').readAsStringSync());
      if (decoded is Map<String, Object?>) info = decoded;
    } on Object {
      info = null;
    }
    final digest = info?['digest'];
    final name = info?['name'];
    final valid =
        info != null &&
        digest is String &&
        BackingAsset.isDigest(digest) &&
        BackingAsset.idOf(digest) == id &&
        name is String &&
        info['sourceRate'] is int &&
        info['sourceChannels'] is int &&
        info['sourceFrames'] is int &&
        info['peaks'] is List;
    if (!valid) {
      if (audio == null) return null;
      return BackingAsset(
        digest: digest is String && BackingAsset.isDigest(digest)
            ? digest
            : 'sha256:$id${'0' * 48}',
        name: _basename(audio.path),
        path: audio.path,
        problem: BackingFailureReason.damaged,
      );
    }
    final path = '${dir.path}/$name';
    return BackingAsset(
      digest: digest,
      name: name,
      path: path,
      sourceRate: info['sourceRate']! as int,
      sourceChannels: info['sourceChannels']! as int,
      sourceFrames: info['sourceFrames']! as int,
      peaks: [for (final p in info['peaks']! as List) (p as num).toDouble()],
      importedAt: switch (info['importedAt']) {
        final String at => DateTime.tryParse(at),
        _ => null,
      },
      problem: File(path).existsSync() ? null : BackingFailureReason.missing,
    );
  }

  static String _basename(String path) {
    final parts = path.split(Platform.pathSeparator);
    return parts.isEmpty ? path : parts.last;
  }

  static const String _info = 'info.json';
  static final RegExp _id = RegExp(r'^[0-9a-f]{16}$');
}
