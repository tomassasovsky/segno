import 'package:equatable/equatable.dart';

/// A view the 7" readout can show (SEG-237): each answers one question from
/// where the player stands.
enum ReadoutView {
  /// The selected track, its state and its wave. Always on.
  selectedTrack,

  /// Every track's state and where its loop is.
  tracks,

  /// Bar and beat, large.
  time,

  /// Song mode's sections: what plays, what is queued, bars left.
  song,

  /// What each pedal does in the foot mode that is on.
  pedals,

  /// The inputs' and outputs' levels, and the last clip.
  levels,
}

/// The views the readout swipes through, in their order, and the one it
/// starts on, as Setup › Displays › Readout views sets them.
class ReadoutViews extends Equatable {
  /// Creates a [ReadoutViews]; [shown] always holds the selected track.
  const new({
    this.shown = const [ReadoutView.selectedTrack],
    this.startsOn = ReadoutView.selectedTrack,
    this.follow = false,
  });

  /// Rebuilds the views from [map] as pushed across the screen link. An
  /// unknown view is left out; the selected track is always shown, and a
  /// start that is not shown reads as the first view.
  factory fromMap(Object? map) {
    if (map is! Map<Object?, Object?>) return const ReadoutViews();
    final names = ReadoutView.values.asNameMap();
    final raw = map['shown'];
    final shown = <ReadoutView>[
      if (raw is List<Object?>)
        for (final name in raw) ?names[name],
    ];
    if (!shown.contains(ReadoutView.selectedTrack)) {
      shown.insert(0, ReadoutView.selectedTrack);
    }
    final start = names[map['startsOn']];
    return ReadoutViews(
      shown: List.unmodifiable(shown.toSet()),
      startsOn: start != null && shown.contains(start) ? start : shown.first,
      follow: map['follow'] == true,
    );
  }

  /// The views that are on, in the order a swipe goes through them.
  final List<ReadoutView> shown;

  /// The view shown when the console starts and after a take-over ends.
  final ReadoutView startsOn;

  /// Whether the readout follows the foot mode: Pedals in any foot mode but
  /// Tracks, the tuner in Tuner mode.
  final bool follow;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'shown': [for (final view in shown) view.name],
    'startsOn': startsOn.name,
    'follow': follow,
  };

  @override
  List<Object?> get props => [shown, startsOn, follow];
}

/// The tuner's reading as the readout shows it in Tuner mode (SEG-237): the
/// note, its octave and how far off it is.
class ReadoutTuner extends Equatable {
  /// Creates a [ReadoutTuner].
  const new({required this.note, required this.octave, required this.cents});

  /// The reading in [map], or null when it carries none.
  static ReadoutTuner? fromMap(Object? map) {
    if (map is! Map<Object?, Object?>) return null;
    final note = map['note'];
    final octave = map['octave'];
    final cents = map['cents'];
    if (note is! String || octave is! int || cents is! int) return null;
    return ReadoutTuner(note: note, octave: octave, cents: cents);
  }

  /// The nearest note's name, sharps only.
  final String note;

  /// Its octave, A4 being 440 Hz.
  final int octave;

  /// Whole cents from the note; negative is flat.
  final int cents;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'note': note,
    'octave': octave,
    'cents': cents,
  };

  @override
  List<Object?> get props => [note, octave, cents];
}

/// What each pedal does in the foot mode that is on (SEG-237), as the main
/// screen words it: the Pedals view and the take-over a mode change shows.
class ReadoutPedals extends Equatable {
  /// Creates a [ReadoutPedals].
  const new({
    required this.title,
    required this.help,
    this.tone = ReadoutModeTone.tracks,
    this.pedals = const [],
  });

  /// The pedals in [map], or null when it carries none.
  static ReadoutPedals? fromMap(Object? map) {
    if (map is! Map<Object?, Object?>) return null;
    final title = map['title'];
    final help = map['help'];
    final raw = map['pedals'];
    if (title is! String || help is! String) return null;
    return ReadoutPedals(
      title: title,
      help: help,
      tone:
          ReadoutModeTone.values.asNameMap()[map['tone']] ??
          ReadoutModeTone.tracks,
      pedals: List.unmodifiable([
        if (raw is List<Object?>)
          for (final pedal in raw) ?ReadoutPedal.fromMap(pedal),
      ]),
    );
  }

  /// The foot mode's name, as its heading.
  final String title;

  /// One line on what the mode's pedals do.
  final String help;

  /// The colour family of the mode, as the stage's mode chip draws it.
  final ReadoutModeTone tone;

  /// Each pedal the views draw, Rec/Play and Stop left out.
  final List<ReadoutPedal> pedals;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'title': title,
    'help': help,
    'tone': tone.name,
    'pedals': [for (final pedal in pedals) pedal.toMap()],
  };

  @override
  List<Object?> get props => [title, help, tone, pedals];
}

/// The colour a foot mode is drawn in. The tools (Fade, Reverse, Speed,
/// Peel, Multiply, Divide, Sessions, Tuner) share one.
enum ReadoutModeTone {
  /// The Tracks mode, which has no colour of its own.
  tracks,

  /// The Mute mode.
  mute,

  /// The FX mode.
  fx,

  /// The Custom mode.
  custom,

  /// The Mixer mode.
  mixer,

  /// Any of the tool modes.
  tool,
}

/// One pedal and what it does now.
class ReadoutPedal extends Equatable {
  /// Creates a [ReadoutPedal].
  const new({
    required this.button,
    required this.name,
    required this.job,
    this.differs = false,
    this.exit = false,
  });

  /// The pedal in [map], or null when it is not one.
  static ReadoutPedal? fromMap(Object? map) {
    if (map is! Map<Object?, Object?>) return null;
    final button = map['button'];
    final name = map['name'];
    final job = map['job'];
    if (button is! String || name is! String || job is! String) return null;
    return ReadoutPedal(
      button: button,
      name: name,
      job: job,
      differs: map['differs'] == true,
      exit: map['exit'] == true,
    );
  }

  /// The pedal, by its button's name (`undo`, `track1`, ...).
  final String button;

  /// The pedal's own name, as its caption.
  final String name;

  /// What it does in this mode; empty when it does nothing.
  final String job;

  /// Whether it does something other than in Tracks mode.
  final bool differs;

  /// Whether it is the way out of the mode, drawn in the mode's colour.
  final bool exit;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'button': button,
    'name': name,
    'job': job,
    'differs': differs,
    'exit': exit,
  };

  @override
  List<Object?> get props => [button, name, job, differs, exit];
}

/// The Levels view's meters (SEG-237).
class ReadoutLevels extends Equatable {
  /// Creates a [ReadoutLevels].
  const new({
    this.inputs = const [],
    this.outputs = const [],
    this.outputChannels = 0,
    this.clipped,
    this.clippedAgo = 0,
  });

  /// The levels in [map], or null when it carries none.
  static ReadoutLevels? fromMap(Object? map) {
    if (map is! Map<Object?, Object?>) return null;
    List<ReadoutMeter> meters(Object? raw) => List.unmodifiable([
      if (raw is List<Object?>)
        for (final meter in raw) ?ReadoutMeter.fromMap(meter),
    ]);
    final ago = map['clippedAgo'];
    // `in:<n>` or `out:<n>`; anything else is no clip.
    final clipped = switch (map['clipped']) {
      final String value
          when RegExp(r'^(in|out):\d+$').hasMatch(value) &&
              int.tryParse(value.split(':').last) != null =>
        value,
      _ => null,
    };
    final channels = map['outputChannels'];
    return ReadoutLevels(
      inputs: meters(map['inputs']),
      outputs: meters(map['outputs']),
      outputChannels: channels is int ? channels : 0,
      clipped: clipped,
      clippedAgo: ago is int ? ago : 0,
    );
  }

  /// Each hardware input.
  final List<ReadoutMeter> inputs;

  /// Each output.
  final List<ReadoutMeter> outputs;

  /// How many output channels the interface has, so an odd last one is
  /// named as a single output rather than a pair.
  final int outputChannels;

  /// The meter that clipped last, while its clip is still marked: `in:<n>`
  /// or `out:<n>`, the index in [inputs] or [outputs].
  final String? clipped;

  /// Whole seconds since it clipped.
  final int clippedAgo;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'inputs': [for (final meter in inputs) meter.toMap()],
    'outputs': [for (final meter in outputs) meter.toMap()],
    'outputChannels': outputChannels,
    'clipped': clipped,
    'clippedAgo': clippedAgo,
  };

  @override
  List<Object?> get props => [
    inputs,
    outputs,
    outputChannels,
    clipped,
    clippedAgo,
  ];
}

/// One meter on the Levels view: its name, how full it is and its peak, in
/// whole percent of the meter, and whether a clip is marked on it.
class ReadoutMeter extends Equatable {
  /// Creates a [ReadoutMeter].
  const new({
    required this.name,
    this.fill = 0,
    this.peak = 0,
    this.clip = false,
  });

  /// The meter in [map], or null when it is not one.
  static ReadoutMeter? fromMap(Object? map) {
    if (map is! Map<Object?, Object?>) return null;
    final name = map['name'];
    final fill = map['fill'];
    final peak = map['peak'];
    if (name is! String || fill is! int || peak is! int) return null;
    return ReadoutMeter(
      name: name,
      fill: fill,
      peak: peak,
      clip: map['clip'] == true,
    );
  }

  /// What the meter is called.
  final String name;

  /// How full it is, `0..100`.
  final int fill;

  /// Its held peak, `0..100`.
  final int peak;

  /// Whether it clipped in the last 5 s.
  final bool clip;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'name': name,
    'fill': fill,
    'peak': peak,
    'clip': clip,
  };

  @override
  List<Object?> get props => [name, fill, peak, clip];
}
