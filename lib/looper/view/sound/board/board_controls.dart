import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_editor_controls.dart';
import 'package:segno/looper/model/fx_labels.dart';
import 'package:segno/looper/view/fx/fx_editor_parts.dart';

/// One control of a pedal seen close up.
class BoardControl {
  const new _({
    required this.entry,
    required this.index,
    required this.label,
    required this.param,
    required this.time,
  });

  /// The pedal.
  final BuiltInEffect entry;

  /// The parameter it sets now: its note's or its time's for a control that
  /// can be either.
  final int index;

  /// Its name.
  final String label;

  /// What it sets.
  final FxParamInfo param;

  /// The note or time it can be, or null.
  final FxNoteTime? time;

  /// Whether it is a few named positions, picked from a list.
  bool get isChoice => time == null && fxParamIsChoice(param);

  /// Whether it is set by time rather than by note.
  bool get onTime => time?.onTime(entry) ?? false;

  /// Where it stands, from 0 to 1.
  double get setting =>
      time == null ? fxEntryShownSetting(entry, index) : entry.params[index];

  /// Where it stands as it comes.
  double get resting => param.defaultValue;

  /// What each parameter it can set is as the pedal comes: a note or a time
  /// has both, and which of the two it is.
  Map<int, double> get asItComes => {
    for (final param in switch (time) {
      final time? => [time.note, time.time, time.choice],
      null => [index],
    })
      param: fxEntryKindSetting(
        entry,
        param,
        fxEntryParam(entry, param).defaultValue,
      ),
  };

  /// What it says, or would say at [at].
  String text(AppLocalizations l10n, {double? at}) =>
      l10n.fxParamValueText(param, (at ?? setting).clamp(0.0, 1.0));

  /// One step of it for a screen reader.
  double get step => param.isStepped ? detent : 0.05;

  /// Its positions by name, for a choice.
  List<String> choices(AppLocalizations l10n) => [
    for (var i = 0; i < param.steps; i++)
      l10n.fxParamValueText(param, i / (param.steps - 1)),
  ];

  /// The position it is at, for a choice.
  int get position => param.positionOf(setting);

  /// One detent of the encoder.
  double get detent => param.isStepped ? 1 / (param.steps - 1) : 0.01;

  /// What to write for it to stand at [setting].
  double written(double setting) {
    final to = setting.clamp(0.0, 1.0);
    if (time == null) return fxEntryKindSetting(entry, index, to);
    return param.isStepped ? param.positionOf(to) / (param.steps - 1) : to;
  }
}

/// The controls of [entry], in order.
List<BoardControl> boardControls(AppLocalizations l10n, TrackEffect entry) {
  if (entry is! BuiltInEffect) return const [];
  final (:params, :keys) = fxEditorControls(entry);
  final times = {for (final t in fxNoteTimes(entry.type)) t.note: t};
  return [
    for (final (i, index) in params.indexed)
      if (times[index] case final time)
        () {
          final shown = time != null && time.onTime(entry) ? time.time : index;
          return BoardControl._(
            entry: entry,
            index: shown,
            label: l10n.fxParamKeyName(keys[i]),
            param: time == null
                ? fxEntryParam(entry, index)
                : entry.type.params[shown],
            time: time,
          );
        }(),
  ];
}
