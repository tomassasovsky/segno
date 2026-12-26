import 'dart:convert';
import 'dart:typed_data';

import 'package:companion_protocol/src/command.dart';
import 'package:companion_protocol/src/command_answer.dart';
import 'package:companion_protocol/src/live.dart';
import 'package:companion_protocol/src/protocol.dart';
import 'package:companion_protocol/src/state_value.dart';
import 'package:companion_protocol/src/wire.dart';

/// What the app says.
sealed class ClientMessage extends WireValue {
  /// Creates a [ClientMessage].
  const new();

  /// Reads a [ClientMessage].
  factory fromJson(Map<String, Object?> json) =>
      switch (json.read<String>('t')) {
        'hello' => ClientHello.fromJson(json),
        'watch' => Watch.fromJson(json),
        'do' => Do.fromJson(json),
        'clock' => ClockAsk.fromJson(json),
        'bye' => ClientBye.fromJson(json),
        _ => throw const CompanionFormatException('t'),
      };
}

/// What the console says.
sealed class ServerMessage extends WireValue {
  /// Creates a [ServerMessage].
  const new();

  /// Reads a [ServerMessage], or returns null for a type this side does not
  /// know: a newer console may send more.
  static ServerMessage? fromJson(Map<String, Object?> json) =>
      switch (json.read<String>('t')) {
        'welcome' => Welcome.fromJson(json),
        'snapshot' => Snapshot.fromJson(json),
        'patch' => Patch.fromJson(json),
        'result' => Result.fromJson(json),
        'meters' => Meters.fromJson(json),
        'anchors' => Anchors.fromJson(json),
        'wave' => Wave.fromJson(json),
        'clock' => ClockReply.fromJson(json),
        'bye' => ServerBye.fromJson(json),
        _ => null,
      };
}

/// Why a side ends the link.
enum ByeReason {
  /// The two sides speak different versions.
  wrongVersion,

  /// The console forgot this device.
  forgotten,

  /// The player turned this off on the console.
  turnedOff,

  /// The console shuts down.
  shuttingDown,

  /// The other side said something that is not the protocol.
  badMessage,

  /// The same device connected again.
  replaced,

  /// The app is done.
  closing,
}

/// The app's first frame. Its fields stay the same in every version, so that
/// the console can always answer it.
final class ClientHello extends ClientMessage {
  /// Creates a [ClientHello].
  const new({
    required this.app,
    required this.language,
    this.protocol = kCompanionProtocolVersion,
  });

  /// Reads a [ClientHello]. A language the console does not have becomes
  /// English.
  factory fromJson(Map<String, Object?> json) {
    final language = json.read<String>('language');
    return ClientHello(
      protocol: json.read('protocol'),
      app: json.read('app'),
      language: kCompanionLanguages.contains(language) ? language : 'en',
    );
  }

  /// The version the app speaks.
  final int protocol;

  /// The app's own version.
  final String app;

  /// The language of the console's texts, one of [kCompanionLanguages].
  final String language;

  @override
  Map<String, Object?> toJson() => {
    't': 'hello',
    'protocol': protocol,
    'app': app,
    'language': language,
  };

  @override
  List<Object?> get props => [protocol, app, language];
}

/// What the app shows, which decides what the console sends.
enum CompanionPage {
  /// The levels.
  mix,

  /// The pedals.
  sounds,

  /// The tempo and the pads.
  beat,

  /// The words of the song.
  words,

  /// The songs and the set.
  songs,

  /// The recorded takes.
  takes,

  /// A take being edited.
  edit,

  /// None of them.
  none,
}

/// What is on the app's screen now.
final class Watch extends ClientMessage {
  /// Creates a [Watch].
  const new(this.page, {this.board});

  /// Reads a [Watch].
  factory fromJson(Map<String, Object?> json) => Watch(
    json.readEnum('page', CompanionPage.values),
    board: json.readOrNull('board'),
  );

  /// The page.
  final CompanionPage page;

  /// The board that is open, a `BoardPlace.text`, or null.
  final String? board;

  @override
  Map<String, Object?> toJson() => {
    't': 'watch',
    'page': page.name,
    'board': ?board,
  };

  @override
  List<Object?> get props => [page, board];
}

/// A command, and when and over which state the player gave it.
final class Do extends ClientMessage {
  /// Creates a [Do].
  const new({
    required this.id,
    required this.revision,
    required this.at,
    required this.command,
  });

  /// Reads a [Do].
  factory fromJson(Map<String, Object?> json) => Do(
    id: json.read('id'),
    revision: json.read('rev'),
    at: json.read('at'),
    command: Command.fromJson(json),
  );

  /// Counts up from 1 on each link.
  final int id;

  /// The last revision the app received.
  final int revision;

  /// When the player acted, in console time (µs).
  final int at;

  /// What to do.
  final Command command;

  /// The command's fields lie beside these, so no command may have a field
  /// called `t`, `id`, `rev` or `at`.
  @override
  Map<String, Object?> toJson() => {
    ...command.toJson(),
    't': 'do',
    'id': id,
    'rev': revision,
    'at': at,
  };

  @override
  List<Object?> get props => [id, revision, at, command];
}

/// Asks for the console's time. It also says that the app is still there.
final class ClockAsk extends ClientMessage {
  /// Creates a [ClockAsk].
  const new(this.t1);

  /// Reads a [ClockAsk].
  factory fromJson(Map<String, Object?> json) => ClockAsk(json.read('t1'));

  /// When the app sent it, in its own time (µs).
  final int t1;

  @override
  Map<String, Object?> toJson() => {'t': 'clock', 't1': t1};

  @override
  List<Object?> get props => [t1];
}

/// The app's last frame.
final class ClientBye extends ClientMessage {
  /// Creates a [ClientBye].
  const new([this.reason = ByeReason.closing]);

  /// Reads a [ClientBye].
  factory fromJson(Map<String, Object?> json) =>
      ClientBye(json.readEnum('reason', ByeReason.values));

  /// Why.
  final ByeReason reason;

  @override
  Map<String, Object?> toJson() => {'t': 'bye', 'reason': reason.name};

  @override
  List<Object?> get props => [reason];
}

/// The console's first frame.
final class Welcome extends ServerMessage {
  /// Creates a [Welcome].
  const new({
    required this.consoleId,
    required this.consoleName,
    required this.boot,
    this.protocol = kCompanionProtocolVersion,
  });

  /// Reads a [Welcome].
  factory fromJson(Map<String, Object?> json) => Welcome(
    protocol: json.read('protocol'),
    consoleId: json.read('consoleId'),
    consoleName: json.read('consoleName'),
    boot: json.read('boot'),
  );

  /// The version the console speaks.
  final int protocol;

  /// The console's id, which never changes.
  final String consoleId;

  /// The console's name.
  final String consoleName;

  /// Another one each time the console starts.
  final String boot;

  @override
  Map<String, Object?> toJson() => {
    't': 'welcome',
    'protocol': protocol,
    'consoleId': consoleId,
    'consoleName': consoleName,
    'boot': boot,
  };

  @override
  List<Object?> get props => [protocol, consoleId, consoleName, boot];
}

/// The whole state, once, right after the [Welcome].
final class Snapshot extends ServerMessage {
  /// Creates a [Snapshot].
  const new({required this.revision, required this.state});

  /// Reads a [Snapshot], without the keys this side does not know.
  factory fromJson(Map<String, Object?> json) => Snapshot(
    revision: json.read('rev'),
    state: {
      for (final MapEntry(:key, :value) in _readState(json).entries)
        key: value ?? (throw CompanionFormatException(key)),
    },
  );

  /// Which session it is: it changes when another one opens.
  final int revision;

  /// The value of each key.
  final Map<String, StateValue> state;

  @override
  Map<String, Object?> toJson() => {
    't': 'snapshot',
    'rev': revision,
    'state': _stateJson(state),
  };

  @override
  List<Object?> get props => [revision, state];
}

/// The keys that changed.
final class Patch extends ServerMessage {
  /// Creates a [Patch].
  const new({required this.revision, required this.state});

  /// Reads a [Patch], without the keys this side does not know.
  factory fromJson(Map<String, Object?> json) =>
      Patch(revision: json.read('rev'), state: _readState(json));

  /// Which session it is.
  final int revision;

  /// The new value of each changed key, null for one that is gone.
  final Map<String, StateValue?> state;

  @override
  Map<String, Object?> toJson() => {
    't': 'patch',
    'rev': revision,
    'state': _stateJson(state),
  };

  @override
  List<Object?> get props => [revision, state];
}

Map<String, StateValue?> _readState(Map<String, Object?> json) {
  final state = <String, StateValue?>{};
  final values = json.read<Map<String, Object?>>('state');
  for (final key in values.keys) {
    if (values[key] == null) {
      state[key] = null;
      continue;
    }
    final value = StateValue.fromJson(key, values.read(key));
    if (value != null) state[key] = value;
  }
  return state;
}

Map<String, Object?> _stateJson(Map<String, StateValue?> state) => {
  for (final MapEntry(:key, :value) in state.entries) key: value?.toJson(),
};

/// The answer to one [Do]. It follows the [Patch] with the state it caused.
final class Result extends ServerMessage {
  /// Creates a [Result].
  const new({required this.id, required this.answer});

  /// Reads a [Result].
  factory fromJson(Map<String, Object?> json) =>
      Result(id: json.read('id'), answer: CommandAnswer.fromJson(json));

  /// The `Do.id` it answers.
  final int id;

  /// The answer.
  final CommandAnswer answer;

  @override
  Map<String, Object?> toJson() => {
    't': 'result',
    'id': id,
    ...answer.toJson(),
  };

  @override
  List<Object?> get props => [id, answer];
}

/// The levels, while a page that shows them is open.
final class Meters extends ServerMessage {
  /// Creates a [Meters].
  const new(this.levels);

  /// Reads a [Meters].
  factory fromJson(Map<String, Object?> json) =>
      Meters(LiveLevels.fromJson(json));

  /// The levels.
  final LiveLevels levels;

  @override
  Map<String, Object?> toJson() => {'t': 'meters', ...levels.toJson()};

  @override
  List<Object?> get props => [levels];
}

/// Where every playhead is. A track that is missing has no loop.
final class Anchors extends ServerMessage {
  /// Creates an [Anchors]. Each anchor's own `at` is [at].
  const new({required this.at, required this.tracks, this.loop});

  /// Reads an [Anchors].
  factory fromJson(Map<String, Object?> json) {
    final at = json.read<int>('at');
    LoopAnchor anchor(Map<String, Object?> json) =>
        LoopAnchor.fromJson(json, at: at);
    return Anchors(
      at: at,
      loop: json['loop'] == null ? null : json.readObject('loop', anchor),
      tracks: {
        for (final MapEntry(key: channel, :value)
            in json.readNumbered<Map<String, Object?>>('tracks').entries)
          channel: anchor(value),
      },
    );
  }

  /// The moment, in console time (µs).
  final int at;

  /// The shared loop, or null when there is none.
  final LoopAnchor? loop;

  /// The loop of each track, by its channel.
  final Map<int, LoopAnchor> tracks;

  @override
  Map<String, Object?> toJson() => {
    't': 'anchors',
    'at': at,
    'loop': ?loop?.toJson(),
    'tracks': numberedJson({
      for (final MapEntry(key: channel, :value) in tracks.entries)
        channel: value.toJson(),
    }),
  };

  @override
  List<Object?> get props => [at, loop, tracks];
}

/// The whole picture of one track's loop.
final class Wave extends ServerMessage {
  /// Creates a [Wave].
  const new({required this.channel, required this.peaks});

  /// Reads a [Wave].
  factory fromJson(Map<String, Object?> json) {
    final Uint8List peaks;
    try {
      peaks = base64Decode(json.read('peaks'));
    } on FormatException {
      throw const CompanionFormatException('peaks');
    }
    if (peaks.length > kPeakCount) {
      throw const CompanionFormatException('peaks');
    }
    return Wave(channel: json.read('ch'), peaks: peaks);
  }

  /// The track, from 0.
  final int channel;

  /// At most [kPeakCount] peaks over the loop, each 0 to 255. None for a
  /// track with no picture.
  final Uint8List peaks;

  @override
  Map<String, Object?> toJson() => {
    't': 'wave',
    'ch': channel,
    'peaks': base64Encode(peaks),
  };

  @override
  List<Object?> get props => [channel, peaks];
}

/// The answer to a [ClockAsk].
final class ClockReply extends ServerMessage {
  /// Creates a [ClockReply].
  const new({required this.t1, required this.t2, required this.t3});

  /// Reads a [ClockReply].
  factory fromJson(Map<String, Object?> json) =>
      ClockReply(t1: json.read('t1'), t2: json.read('t2'), t3: json.read('t3'));

  /// The [ClockAsk.t1] it answers.
  final int t1;

  /// When the question came, in console time (µs).
  final int t2;

  /// When this answer left, in console time (µs).
  final int t3;

  @override
  Map<String, Object?> toJson() => {'t': 'clock', 't1': t1, 't2': t2, 't3': t3};

  @override
  List<Object?> get props => [t1, t2, t3];
}

/// The console's last frame. In place of a [Welcome] it says that the
/// versions differ, so its fields stay the same in every version.
final class ServerBye extends ServerMessage {
  /// Creates a [ServerBye].
  const new(this.reason, {this.protocol});

  /// Reads a [ServerBye].
  factory fromJson(Map<String, Object?> json) => ServerBye(
    json.readEnum('reason', ByeReason.values),
    protocol: json.readOrNull('protocol'),
  );

  /// Why.
  final ByeReason reason;

  /// The console's version, with [ByeReason.wrongVersion].
  final int? protocol;

  @override
  Map<String, Object?> toJson() => {
    't': 'bye',
    'reason': reason.name,
    'protocol': ?protocol,
  };

  @override
  List<Object?> get props => [reason, protocol];
}
