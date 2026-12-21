import 'package:material_ui/material_ui.dart';

/// The 7" readout's colours as the redesign boards draw them (SEG-237,
/// `7-inch readout / Readouts`, `Readout views`, `Setup: readout views`),
/// beside the stage palette's ink, muted text and ground they share.
abstract final class ReadoutPalette {
  /// The readout's ground.
  static const Color ground = Color(0xFF050506);

  /// Faint text: track numbers, the bar numbers, the section that is done.
  static const Color faint = Color(0xFF6B6B75);

  /// The bar lines under the wave, and the tuner's line.
  static const Color rule = Color(0xFF26262C);

  /// A view dot that is not on.
  static const Color dot = Color(0xFF3A3A44);

  /// A track tile's ground.
  static const Color tile = Color(0xFF0B0B0E);

  /// A track tile's edge, and a section's.
  static const Color tileEdge = Color(0xFF1E1E24);

  /// The empty part of a loop's bar and a beat still to come.
  static const Color well = Color(0xFF1C1C22);

  /// A beat that has passed.
  static const Color beatPast = Color(0xFF1F3A1F);

  /// The section that sounds.
  static const Color sectionNow = Color(0xFF0F2410);

  /// Playing, and the countdown.
  static const Color playing = Color(0xFF4CDA4A);

  /// Overdubbing, and a tuner reading that is off.
  static const Color overdub = Color(0xFFFFB020);

  /// Recording.
  static const Color recording = Color(0xFFFF3B4E);

  /// Muted, and stopped.
  static const Color muted = Color(0xFF8C8C96);

  /// Empty.
  static const Color empty = Color(0xFF4A4A55);

  /// The tuner's quarter marks.
  static const Color tick = Color(0xFF3A3A42);

  /// A Setup block's ground.
  static const Color block = Color(0xFF08080A);

  /// A Setup block's edge, and the rules between its rows.
  static const Color blockEdge = Color(0xFF1A1A1F);

  /// A switch that is off.
  static const Color switchOff = Color(0xFF26262C);

  /// The selection tick.
  static const Color sky = Color(0xFF38BDF8);

  /// The Mixer mode's colour, for its name and its way out on the Pedals
  /// view and the foot mode take-over, as the stage's mode chip draws it.
  static const Color modeMixer = Color(0xFF2DD4BF);

  /// The FX mode's colour.
  static const Color modeFx = Color(0xFFA78BFA);

  /// The Custom mode's colour.
  static const Color modeCustom = Color(0xFFF472B6);

  /// The Mute mode's colour.
  static const Color modeMute = Color(0xFF4CDA4A);

  /// The tool modes' shared colour (Fade, Reverse, Speed, Peel, Multiply,
  /// Divide, Sessions, Tuner).
  static const Color modeTool = Color(0xFF93C5FD);

  /// A level meter's empty well.
  static const Color meterWell = Color(0xFF15151A);

  /// A pressed control's highlight on the readout setup page.
  static const Color pressed = Color(0x1FF3F4F7);
}
