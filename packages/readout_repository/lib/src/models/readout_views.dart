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
}

/// The views the readout swipes through, in their order, and the one it
/// starts on, as Setup › Displays › Readout views sets them.
class ReadoutViews extends Equatable {
  /// Creates a [ReadoutViews]; [shown] always holds the selected track.
  const new({
    this.shown = const [ReadoutView.selectedTrack],
    this.startsOn = ReadoutView.selectedTrack,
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
    );
  }

  /// The views that are on, in the order a swipe goes through them.
  final List<ReadoutView> shown;

  /// The view shown when the console starts and after a take-over ends.
  final ReadoutView startsOn;

  /// Channel-encodable form.
  Map<String, Object?> toMap() => {
    'shown': [for (final view in shown) view.name],
    'startsOn': startsOn.name,
  };

  @override
  List<Object?> get props => [shown, startsOn];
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
