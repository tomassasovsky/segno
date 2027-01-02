import 'package:material_ui/material_ui.dart';

/// The colours of the design. A track has one colour, wherever it shows up.
class CompanionColors extends ThemeExtension<CompanionColors> {
  /// Creates a [CompanionColors].
  new();

  /// Text, and the ground of what is chosen.
  final Color ink = const Color(0xFFF3F4F7);

  /// The words on a button.
  final Color label = const Color(0xFFD6D6DE);

  /// Text of second rank, such as the name of a slider.
  final Color sub = const Color(0xFFA0A0AA);

  /// Captions.
  final Color dim = const Color(0xFF84848F);

  /// Text on [ink] and on a track's colour.
  final Color onInk = const Color(0xFF111111);

  /// Captions on what is chosen.
  final Color onInkDim = const Color(0xFF6B6B75);

  /// The ground of a dock, a dialog and a row of segments.
  final Color card = const Color(0xFF17171C);

  /// The ground of a tile.
  final Color tile = const Color(0xFF15151A);

  /// The ground of one track's column on Mix.
  final Color column = const Color(0xFF101014);

  /// A button that lies on a [card], and the chosen tab.
  final Color raised = const Color(0xFF26262F);

  /// One of a dialog's choices.
  final Color option = const Color(0xFF1F1F26);

  /// The ground of a text field and of the tabs of a phone.
  final Color well = const Color(0xFF0E0E12);

  /// A bar that is not filled yet.
  final Color faderWell = const Color(0xFF24242C);

  /// A thin line around or beside something.
  final Color rail = const Color(0xFF34343E);

  /// The ground of a row that a finger lifted.
  final Color lifted = const Color(0xFF2A2A32);

  /// The level of a fader whose track is muted.
  final Color muted = const Color(0xFF4A4A55);

  /// A dot that says something is off.
  final Color off = const Color(0xFF5A5A64);

  /// A dot that says something is on.
  final Color on = const Color(0xFF34D399);

  /// Something to look at, and the star of a take that is kept.
  final Color attention = const Color(0xFFFFC857);

  /// The ground of what records.
  final Color record = const Color(0xFFEF4444);

  /// Text about something wrong.
  final Color error = const Color(0xFFFF7785);

  /// The ring around what the keyboard is on.
  final Color focus = const Color(0xFF38BDF8);

  /// Laid over what a finger presses.
  final Color pressed = const Color(0x1CFFFFFF);

  /// Laid over the page behind a dialog.
  final Color scrim = const Color(0xB80A0A0C);

  /// A square of a grid with nothing in it.
  final Color emptySquare = const Color(0x08FFFFFF);

  /// What belongs to no track.
  final Color noTrack = const Color(0xFF8C8C96);

  /// The level of an output.
  final Color output = const Color(0xFF4CDA4A);

  /// The colours of the tracks, in their order.
  final List<Color> tracks = const [
    Color(0xFFFF6B4A),
    Color(0xFFFFB93D),
    Color(0xFF2FD6B0),
    Color(0xFF9B85FF),
    Color(0xFFFF6FAE),
    Color(0xFF9BE04A),
    Color(0xFF45AEFF),
    Color(0xFFF2DDB0),
  ];

  /// The colour of the track at [index]. They start over after the last one.
  Color track(int index) => tracks[index % tracks.length];

  /// The colour of an input: that of the first of the [tracks] it records to.
  Color input(Iterable<int> tracks) =>
      tracks.isEmpty ? noTrack : track(tracks.first);

  /// The ground of a square of a grid whose track has the color [track].
  Color square(Color track) => Color.lerp(tile, track, .17)!;

  /// The ground of a square that an edit changes together with the picked one.
  Color linkedSquare(Color track) => Color.lerp(tile, track, .46)!;

  // There is one look, on every device and at every time of the day: nothing
  // to vary, and nothing to blend.
  @override
  CompanionColors copyWith() => this;

  @override
  CompanionColors lerp(CompanionColors? other, double t) => this;
}
