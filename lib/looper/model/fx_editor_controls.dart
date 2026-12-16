import 'package:looper_repository/looper_repository.dart';

/// The controls the rack editor lists under [entry]'s pedal, top to bottom:
/// [controls] (the entry's [fxEntryControls]) as they are, except for the
/// Harmonizer's.
///
/// The Harmonizer lists only the controls its mode reads: the key, the scale
/// and the voices' scale intervals in Scale, the chord's source and their
/// chord intervals in Auto. Tightness is listed where [controls] has it, in
/// the Vocal Tuner Rack.
/// Its voices come before the levels and the equaliser, so what it sings is
/// above how it is mixed.
///
/// Only the list changes with the mode. A pedal or MIDI control can hold any
/// of the entry's controls, and keeps it while the mode hides it here.
({List<int> params, List<String> keys}) fxEditorControls(
  BuiltInEffect entry,
  ({List<int> params, List<String> keys}) controls,
) {
  if (entry.type != TrackEffectType.harmonizer) return controls;
  // A choice of two, Auto and Scale.
  final scale =
      entry.params[controls.params[controls.keys.indexOf('harm_mode')]] >= 0.5;
  final listed = [
    'harm_mode',
    if (scale) ...['harm_key', 'harm_scale'] else 'harm_source',
    'harm_stereo',
    if (controls.keys.contains('tightness')) 'tightness',
    for (final voice in const ['voice_1', 'voice_2']) ...[
      voice,
      if (scale) '${voice}_interval' else '${voice}_chord_interval',
      for (final own in const ['level', 'gender', 'pan', 'delay'])
        '${voice}_$own',
    ],
    'lead_level',
    'harm_level',
    for (final band in const ['low', 'mid', 'high']) ...[
      '${band}_gain',
      '${band}_freq',
    ],
  ];
  return (
    params: [
      for (final key in listed) controls.params[controls.keys.indexOf(key)],
    ],
    keys: listed,
  );
}
