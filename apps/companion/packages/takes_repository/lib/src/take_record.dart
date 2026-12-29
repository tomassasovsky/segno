import 'package:companion_protocol/companion_protocol.dart';
import 'package:takes_repository/src/local_take.dart';

/// What the document of takes says of one: a [LocalTake] without the path of
/// its folder, which changes, and what each file is that came whole.
class TakeRecord {
  /// Creates a [TakeRecord].
  const new({
    this.files = const {},
    this.content,
    this.trim,
    this.balance = const TakeBalance(),
    this.kept = false,
  });

  /// Reads a [TakeRecord]. What is not there or is something else is as it
  /// would be in a new one.
  factory fromJson(Map<String, Object?> json) => TakeRecord(
    files: switch (json['files']) {
      final Map<String, Object?> files => {
        for (final MapEntry(:key, :value) in files.entries)
          if (value case {'etag': final String etag, 'bytes': final int bytes})
            key: (etag: etag, bytes: bytes),
      },
      _ => const {},
    },
    content: switch (json['content']) {
      final Map<String, Object?> content => TakeContent.fromJson(content),
      _ => null,
    },
    trim: switch (json['trim']) {
      [final int from, final int to] => TakeStretch(from: from, to: to),
      _ => null,
    },
    balance: TakeBalance(
      tracks: _gainsOf(json['tracks']),
      inputs: _gainsOf(json['inputs']),
    ),
    kept: json['kept'] == true,
  );

  static Map<int, double> _gainsOf(Object? json) => {
    if (json is Map<String, Object?>)
      for (final MapEntry(:key, :value) in json.entries)
        if ((int.tryParse(key), value) case (final id?, final num gain))
          id: gain.toDouble(),
  };

  /// The tag and the size of each file that came whole, by its name in the
  /// take.
  final Map<String, ({String etag, int bytes})> files;

  /// What its files make up together, or null while some are still to come.
  final TakeContent? content;

  /// [LocalTake.trim].
  final TakeStretch? trim;

  /// [LocalTake.balance].
  final TakeBalance balance;

  /// [LocalTake.kept].
  final bool kept;

  /// Whether the player has anything of this take here.
  bool get isKnown =>
      kept || content != null || trim != null || !balance.isAsPlayed;

  /// This record with some of it replaced.
  TakeRecord copyWith({
    Map<String, ({String etag, int bytes})>? files,
    TakeContent? content,
    TakeStretch? trim,
    TakeBalance? balance,
    bool? kept,
  }) => TakeRecord(
    files: files ?? this.files,
    content: content ?? this.content,
    trim: trim ?? this.trim,
    balance: balance ?? this.balance,
    kept: kept ?? this.kept,
  );

  /// This record now that [file] is here whole.
  TakeRecord withFile(TakeFileInfo file) => copyWith(
    files: {...files, file.name: (etag: file.etag, bytes: file.bytes)},
  );

  /// The JSON that [TakeRecord.fromJson] reads.
  Map<String, Object?> toJson() => {
    'files': files.map(
      (name, file) => MapEntry(name, {'etag': file.etag, 'bytes': file.bytes}),
    ),
    'content': ?content?.toJson(),
    'trim': ?switch (trim) {
      TakeStretch(:final from, :final to) => [from, to],
      null => null,
    },
    'tracks': balance.tracks.map(_gainToJson),
    'inputs': balance.inputs.map(_gainToJson),
    'kept': kept,
  };

  static MapEntry<String, double> _gainToJson(int id, double gain) =>
      MapEntry('$id', gain);

  /// The take [id] as the app sees it, with its files at [path]. Without one it
  /// has none.
  LocalTake toTake(String id, {required String? path}) => LocalTake(
    id: id,
    folder: switch ((content, path)) {
      (final content?, final path?) => TakeFolder(
        path: path,
        files: content.files,
        name: content.name,
        at: content.at,
        sampleRate: content.sampleRate,
        frames: content.frames,
        dry: content.dry,
      ),
      _ => null,
    },
    trim: trim,
    balance: balance,
    kept: kept,
  );
}

/// What the files of a take make up together: a [TakeFolder] without its path.
class TakeContent {
  /// Creates a [TakeContent].
  const new({
    required this.files,
    required this.name,
    required this.at,
    required this.sampleRate,
    required this.frames,
    this.dry = const {},
  });

  /// Reads a [TakeContent], or null when something of it is missing.
  static TakeContent? fromJson(Map<String, Object?> json) => switch (json) {
    {
      'files': final String files,
      'name': final String name,
      'sampleRate': final int sampleRate,
      'frames': final int frames,
    } =>
      TakeContent(
        files: files == TakeFiles.everyTrack.name
            ? TakeFiles.everyTrack
            : TakeFiles.mix,
        name: name,
        at: switch (json['at']) {
          final String at => DateTime.tryParse(at),
          _ => null,
        },
        sampleRate: sampleRate,
        frames: frames,
        dry: switch (json['dry']) {
          final List<Object?> dry => dry.whereType<int>().toSet(),
          _ => const {},
        },
      ),
    _ => null,
  };

  /// [TakeFolder.files].
  final TakeFiles files;

  /// [TakeFolder.name].
  final String name;

  /// [TakeFolder.at].
  final DateTime? at;

  /// [TakeFolder.sampleRate].
  final int sampleRate;

  /// [TakeFolder.frames].
  final int frames;

  /// [TakeFolder.dry].
  final Set<int> dry;

  /// This content with the dry stems of one track more.
  TakeContent withDry(int channel) => TakeContent(
    files: files,
    name: name,
    at: at,
    sampleRate: sampleRate,
    frames: frames,
    dry: {...dry, channel},
  );

  /// This content with no more than the mix. It keeps [dry], so that those
  /// stems come again with the tracks.
  TakeContent get mixOnly => TakeContent(
    files: TakeFiles.mix,
    name: name,
    at: at,
    sampleRate: sampleRate,
    frames: frames,
    dry: dry,
  );

  /// The JSON that [TakeContent.fromJson] reads.
  Map<String, Object?> toJson() => {
    'files': files.name,
    'name': name,
    'at': ?at?.toIso8601String(),
    'sampleRate': sampleRate,
    'frames': frames,
    'dry': dry.toList(),
  };
}
