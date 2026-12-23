import 'package:looper_repository/looper_repository.dart';

/// The controls an editor of [entry] lists, top to bottom: the entry's
/// [fxEntryControls], except that a time set by note or by time is one row,
/// its note's, and for the Harmonizer's.
///
/// The Harmonizer lists only the controls its mode reads: the key, the scale
/// and the voices' scale intervals in Scale, the chord's source and their
/// chord intervals in Auto.
/// Its voices come before the levels and the equaliser, so what it sings is
/// above how it is mixed.
///
/// Only the list changes with the mode. A pedal or MIDI control can hold any
/// of the entry's controls, and keeps it while the mode hides it here.
({List<int> params, List<String> keys}) fxEditorControls(BuiltInEffect entry) {
  final controls = _withoutTimes(entry, fxEntryControls(entry));
  if (entry.type != TrackEffectType.harmonizer) return controls;
  // A choice of two, Auto and Scale.
  final scale =
      entry.params[controls.params[controls.keys.indexOf('harm_mode')]] >= 0.5;
  final listed = [
    'harm_mode',
    if (scale) ...['harm_key', 'harm_scale'] else 'harm_source',
    'harm_stereo',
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

/// The controls [entry]'s drawn pedal may show as knobs: its
/// [fxEntryControls], a time set by note or by time being one knob under the
/// note's name, at whichever of the two the entry runs at.
({List<int> params, List<String> keys}) fxPedalControls(BuiltInEffect entry) {
  final controls = _withoutTimes(entry, fxEntryControls(entry));
  final onTime = {
    for (final t in fxNoteTimes(entry.type))
      if (t.onTime(entry)) t.note: t.time,
  };
  return (
    params: [for (final i in controls.params) onTime[i] ?? i],
    keys: controls.keys,
  );
}

/// [controls] less each [FxNoteTime]'s choice and time, which its note's row
/// or knob stands for.
({List<int> params, List<String> keys}) _withoutTimes(
  BuiltInEffect entry,
  ({List<int> params, List<String> keys}) controls,
) {
  final hidden = {
    for (final t in fxNoteTimes(entry.type)) ...[t.choice, t.time],
  };
  return (
    params: [
      for (final i in controls.params)
        if (!hidden.contains(i)) i,
    ],
    keys: [
      for (final (n, key) in controls.keys.indexed)
        if (!hidden.contains(controls.params[n])) key,
    ],
  );
}
