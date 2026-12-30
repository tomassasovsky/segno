part of 'state_value.dart';

/// The console's instruments. The key is missing on a console that has none.
final class InstrumentsInfo extends StateValue {
  /// Creates an [InstrumentsInfo].
  const new({required this.kits, required this.sounds, required this.canAdd});

  /// Reads an [InstrumentsInfo].
  factory fromJson(Map<String, Object?> json) => InstrumentsInfo(
    kits: json.readObjects('kits', KitInfo.fromJson),
    sounds: json.readObjects('sounds', KitSound.fromJson),
    canAdd: json.read('canAdd'),
  );

  /// The drum kits.
  final List<KitInfo> kits;

  /// The sounds a kit can have.
  final List<KitSound> sounds;

  /// Whether there is room for another kit.
  final bool canAdd;

  @override
  Map<String, Object?> toJson() => {
    'kits': _jsonOf(kits),
    'sounds': _jsonOf(sounds),
    'canAdd': canAdd,
  };

  @override
  List<Object?> get props => [kits, sounds, canAdd];
}

/// One drum kit.
class KitInfo extends WireValue {
  /// Creates a [KitInfo].
  const new({
    required this.id,
    required this.input,
    required this.name,
    required this.sound,
    required this.pads,
  });

  /// Reads a [KitInfo].
  factory fromJson(Map<String, Object?> json) => KitInfo(
    id: json.read('id'),
    input: json.read('input'),
    name: json.read('name'),
    sound: json.read('sound'),
    pads: json.readObjects('pads', PadInfo.fromJson),
  );

  /// Its id.
  final String id;

  /// The input it plays into. Its level is that input's.
  final int input;

  /// Its name.
  final String name;

  /// The id of its [KitSound].
  final String sound;

  /// Its pads.
  final List<PadInfo> pads;

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'input': input,
    'name': name,
    'sound': sound,
    'pads': _jsonOf(pads),
  };

  @override
  List<Object?> get props => [id, input, name, sound, pads];
}

/// What a pad plays, for its picture and its name.
enum PadKind {
  /// The kick.
  kick,

  /// The snare.
  snare,

  /// The clap.
  clap,

  /// The hi-hat.
  hat,

  /// The first pad of a kit that names none.
  pad1,

  /// The second.
  pad2,

  /// The third.
  pad3,

  /// The fourth.
  pad4,

  /// The fifth.
  pad5,

  /// The sixth.
  pad6,

  /// The seventh.
  pad7,

  /// The eighth.
  pad8,
}

/// One pad of a kit.
class PadInfo extends WireValue {
  /// Creates a [PadInfo].
  const new({required this.note, required this.kind});

  /// Reads a [PadInfo].
  factory fromJson(Map<String, Object?> json) => PadInfo(
    note: json.read('note'),
    kind: json.readEnum('kind', PadKind.values),
  );

  /// What `HitPad` sends. The app knows no notes.
  final int note;

  /// What it plays.
  final PadKind kind;

  @override
  Map<String, Object?> toJson() => {'note': note, 'kind': kind.name};

  @override
  List<Object?> get props => [note, kind];
}

/// A sound a kit can have.
class KitSound extends WireValue {
  /// Creates a [KitSound].
  const new({required this.id, required this.name});

  /// Reads a [KitSound].
  factory fromJson(Map<String, Object?> json) =>
      KitSound(id: json.read('id'), name: json.read('name'));

  /// Its id.
  final String id;

  /// Its name.
  final String name;

  @override
  Map<String, Object?> toJson() => {'id': id, 'name': name};

  @override
  List<Object?> get props => [id, name];
}

/// Whether the console works on its sessions.
enum SessionsStatus {
  /// Nothing happens.
  idle,

  /// One opens or saves.
  working,

  /// The last action failed.
  failed,
}

/// The console's sessions.
final class SessionsInfo extends StateValue {
  /// Creates a [SessionsInfo].
  const new({
    required this.status,
    required this.items,
    this.current,
    this.currentName,
    this.error,
    this.failed,
  });

  /// Reads a [SessionsInfo].
  factory fromJson(Map<String, Object?> json) => SessionsInfo(
    current: json.readOrNull('current'),
    currentName: json.readOrNull('currentName'),
    status: json.readEnum('status', SessionsStatus.values),
    error: json.readOrNull('error'),
    failed: json.readOrNull('failed'),
    items: json.readObjects('items', SessionItem.fromJson),
  );

  /// The id of the open session, or null when none is open.
  final String? current;

  /// The name of the open session.
  final String? currentName;

  /// What happens now.
  final SessionsStatus status;

  /// What the console calls the last failure. It is a name for the app to
  /// find words for, and no text for people.
  final String? error;

  /// The id of the session the last failure is about.
  final String? failed;

  /// The saved sessions.
  final List<SessionItem> items;

  @override
  Map<String, Object?> toJson() => {
    'current': ?current,
    'currentName': ?currentName,
    'status': status.name,
    'error': ?error,
    'failed': ?failed,
    'items': _jsonOf(items),
  };

  @override
  List<Object?> get props => [
    current,
    currentName,
    status,
    error,
    failed,
    items,
  ];
}

/// One saved session.
class SessionItem extends WireValue {
  /// Creates a [SessionItem].
  const new({
    required this.id,
    required this.name,
    required this.tracks,
    required this.bpm,
    required this.numerator,
    required this.denominator,
  });

  /// Reads a [SessionItem].
  factory fromJson(Map<String, Object?> json) => SessionItem(
    id: json.read('id'),
    name: json.read('name'),
    tracks: json.read('tracks'),
    bpm: json.readDouble('bpm'),
    numerator: json.read('num'),
    denominator: json.read('den'),
  );

  /// Its id.
  final String id;

  /// Its name.
  final String name;

  /// How many of its tracks hold something.
  final int tracks;

  /// Its tempo, or 0 when it has none.
  final double bpm;

  /// The beats in its bar.
  final int numerator;

  /// The note that its beat is.
  final int denominator;

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'tracks': tracks,
    'bpm': bpm,
    'num': numerator,
    'den': denominator,
  };

  @override
  List<Object?> get props => [id, name, tracks, bpm, numerator, denominator];
}

/// Whether a take has a file for each track.
enum StemsStatus {
  /// It has.
  ready,

  /// The console still writes them.
  coming,

  /// It has none.
  none,
}

/// The recorded takes, newest first.
final class TakesInfo extends StateValue {
  /// Creates a [TakesInfo].
  const new(this.items);

  /// Reads a [TakesInfo].
  factory fromJson(Map<String, Object?> json) =>
      TakesInfo(json.readObjects('items', TakeItem.fromJson));

  /// The takes.
  final List<TakeItem> items;

  @override
  Map<String, Object?> toJson() => {'items': _jsonOf(items)};

  @override
  List<Object?> get props => [items];
}

/// One recorded take.
class TakeItem extends WireValue {
  /// Creates a [TakeItem].
  const new({
    required this.id,
    required this.name,
    required this.seconds,
    required this.stems,
    required this.bytes,
    this.at,
  });

  /// Reads a [TakeItem].
  factory fromJson(Map<String, Object?> json) => TakeItem(
    id: _safeId(json, 'id'),
    name: json.read('name'),
    at: _dateOrNull(json, 'at'),
    seconds: json.readDouble('seconds'),
    stems: json.readEnum('stems', StemsStatus.values),
    bytes: json.read('bytes'),
  );

  // A device names files and folders after it, so nothing in it may lead out
  // of them.
  static String _safeId(Map<String, Object?> json, String key) {
    final id = json.read<String>(key);
    return _fileName.hasMatch(id) ? id : throw CompanionFormatException(key);
  }

  static final RegExp _fileName = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  static DateTime? _dateOrNull(Map<String, Object?> json, String key) {
    final text = json.readOrNull<String>(key);
    if (text == null) return null;
    final date = _isoDate.hasMatch(text) ? DateTime.tryParse(text) : null;
    return date ?? (throw CompanionFormatException(key));
  }

  // Dart also reads years its own DateTime then refuses with an Error.
  static final RegExp _isoDate = RegExp(r'^\d{4}-\d\d-\d\dT');

  /// Its id, which a new name does not change: letters, digits, `-` and `_`.
  final String id;

  /// Its name.
  final String name;

  /// When it began, or null when its file does not say.
  final DateTime? at;

  /// How long it is.
  final double seconds;

  /// Whether it has a file for each track.
  final StemsStatus stems;

  /// The size of everything a device can download of it.
  final int bytes;

  @override
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    // Without a zone the device would read it in its own.
    'at': ?at?.toUtc().toIso8601String(),
    'seconds': seconds,
    'stems': stems.name,
    'bytes': bytes,
  };

  @override
  List<Object?> get props => [id, name, at, seconds, stems, bytes];
}
