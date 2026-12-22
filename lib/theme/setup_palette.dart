import 'package:material_ui/material_ui.dart';

/// Setup's colours as the redesign boards draw them (SEG-234, the `Library
/// and Setup` and `Setup pages` canvas pages, written by
/// `gen_setup_pages.py`). Setup's frame, blocks, options and rows use these
/// values exactly.
abstract final class SetupPalette {
  /// The page ground and the band.
  static const Color ground = Color(0xFF050506);

  /// The rule under the band, a block's edge and a row's divider.
  static const Color rule = Color(0xFF1A1A1F);

  /// Primary text.
  static const Color ink = Color(0xFFF3F4F7);

  /// Secondary text: a block's help, a row's value.
  static const Color muted = Color(0xFFA0A0AA);

  /// Quieter text: the home's hint, a chevron.
  static const Color dim = Color(0xFF8C8C96);

  /// An outlined button's label.
  static const Color buttonText = Color(0xFFD4D4DA);

  /// An option's and an outlined button's edge.
  static const Color line = Color(0xFF2E2E36);

  /// A block's ground.
  static const Color block = Color(0xFF08080A);

  /// A pick row's edge (an update package, an interface).
  static const Color pickEdge = Color(0xFF2A2A32);

  /// A tag's ground (IN USE).
  static const Color tag = Color(0xFF1C1C22);

  /// An option's ground.
  static const Color option = Color(0xFF0D0D10);

  /// A chosen option's ground.
  static const Color optionChosen = Color(0xFF17171C);

  /// A slider's track, and the stepper's buttons.
  static const Color track = Color(0xFF15151A);

  /// A slider's filled part.
  static const Color trackFill = Color(0xFF3A3A44);

  /// The chosen loop mode's picture fill, the board's light sky (SetupLoop).
  static const Color loopModePicture = Color(0xFF7DD3FC);

  /// A switch's ground when off.
  static const Color switchOff = Color(0xFF26262C);

  /// A switch's knob when off.
  static const Color knobOff = Color(0xFF6B6B75);

  /// The encoder's focus: a block's edge while a control in it has focus.
  static const Color focus = Color(0xFF38BDF8);

  /// The ring outside the focus edge, the focus at 25%.
  static const Color focusRing = Color(0x4038BDF8);

  /// A home tile's ground, top to bottom.
  static const List<Color> tileGround = [Color(0xFF121217), Color(0xFF0B0B0E)];

  /// A home tile's edge.
  static const Color tileEdge = Color(0xFF222228);

  /// The small captions of a range's ends (MIDI mapping).
  static const Color caption = Color(0xFF6B6B75);

  /// The dashed edge of the Learn row while it listens, and the quiet lines
  /// of the controller drawing.
  static const Color outline = Color(0xFF4A4A55);

  /// A mix value's dot and range (a level, a pan).
  static const Color mixValue = Color(0xFF3B82F6);

  /// An effect's dot and range.
  static const Color fxValue = Color(0xFFC084FC);

  /// The page under an open sheet: the ground at 62 %.
  static const Color scrim = Color(0x9E050506);

  /// My sounds under one of its bottom sheets, dimmed to 72%.
  static const Color bottomSheetScrim = Color(0xB8050506);

  /// A sheet's ground.
  static const Color sheet = Color(0xFF121216);

  /// A sheet's edge.
  static const Color sheetEdge = Color(0xFF2A2A32);

  /// Green: connected, playing, a level.
  static const Color green = Color(0xFF4CDA4A);

  /// Amber: overdub.
  static const Color amber = Color(0xFFFFB020);

  /// Red: recording.
  static const Color red = Color(0xFFFF3B4E);

  /// A tile picture's empty well (the pedal keys' ground, the storage bar).
  static const Color artWell = Color(0xFF121216);

  /// A tile picture's unlit key.
  static const Color artKey = Color(0xFF17171C);

  /// A tile picture's key edge.
  static const Color artKeyEdge = Color(0xFF3A3A42);

  /// A tile picture's faint line.
  static const Color artFaint = Color(0xFF1C1C22);

  /// A tile picture's arrow.
  static const Color artArrow = Color(0xFF5A5A64);

  /// The Loop picture's unplayed ring.
  static const Color artRingOff = Color(0xFF22322A);

  /// The storage bar's sessions and takes.
  static const Color storageSessions = Color(0xFF7DD3FC);

  /// The storage bar's captures.
  static const Color storageCaptures = Color(0xFFA78BFA);

  /// The storage bar's plug-ins.
  static const Color storagePlugins = Color(0xFF2DD4BF);

  /// The storage bar's system and updates (the off knob's grey).
  static const Color storageSystem = knobOff;

  /// A Setup sheet's drop shadow.
  static const Color sheetShadow = Color(0xB3000000);

  /// The input meter's good-level band.
  static const Color meterBand = Color(0x294CDA4A);

  /// The input meter's good-level band edges.
  static const Color meterBandEdge = Color(0x804CDA4A);

  /// A pedal cap's ground under its label, in the pedal board drawing.
  static const Color capGround = Color(0xFF0B0B0E);

  /// A character key on the on-screen keyboard (Keyboard boards).
  static const Color keyChar = Color(0xFF24242C);

  /// A modifier key: shift off, delete, 123, the pad's point.
  static const Color keyMod = Color(0xFF17171C);

  /// The keyboard panel's text field ground.
  static const Color fieldGround = Color(0xFF0B0B0E);

  /// The line under the keyboard panel's field.
  static const Color faint = Color(0xFF5A5A64);

  /// The dimmed screen behind the keyboard panel.
  static const Color keyboardScrim = Color(0x8C050506);
}
