import 'package:looper_repository/looper_repository.dart';
import 'package:segno/audio_setup/view/level_labels.dart'
    show routingPlacementLabel;
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/view/gain_readout.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/fade_time_label.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:settings_repository/settings_repository.dart' show FadeUnit;

/// The unit a saved normalized endpoint represents on its actual control.
/// The same text is used by MIDI and External rows and endpoint editors. A
/// Fade time reads in [fadeUnit], the one in use: the same travel is another
/// time in the other.
String controlValueReadout(
  AppLocalizations l10n,
  ControlValueTarget target,
  double normalized, {
  required FadeUnit fadeUnit,
}) => switch (target) {
  TrackVolumeTarget() || LaneVolumeTarget() => gainReadout(
    (target as MixValueTarget).toDomain(normalized),
  ),
  TrackPanTarget() ||
  InputPanTarget() ||
  InstrumentPanTarget() ||
  PairBalanceTarget() ||
  OutputBalanceTarget() => routingPlacementLabel(
    l10n,
    (target as MixValueTarget).toDomain(normalized),
  ),
  MonitorVolumeTarget() || InstrumentLevelTarget() =>
    '${((target as MixValueTarget).toDomain(normalized) * 100).round()}%',
  OutputLevelTarget() || FxParamTarget() => '${(normalized * 100).round()}%',
  ClickVolumeTarget() => l10n.loopClickVolumeReadout(
    (target.toDomain(normalized) * 100).round(),
  ),
  ClickModeValueTarget() => clickModeReadout(l10n, target.toDomain(normalized)),
  CountInValueTarget() => countInLabels(l10n)[target.toDomain(normalized)]!,
  DecayValueTarget() => _decayReadout(l10n, target.toDomain(normalized)),
  OneShotValueTarget() =>
    target.toDomain(normalized) ? l10n.loopPlaybackOnce : l10n.loopPlaybackLoop,
  RecordLengthValueTarget() => _lengthReadout(
    l10n,
    target.toDomain(normalized),
  ),
  RecordTimingValueTarget() => recordTimingReadout(
    l10n,
    target.toDomain(normalized),
  ),
  FadeValueTarget() => fadeTimeLabel(
    l10n,
    fadeUnit,
    target.toDomain(normalized, fadeUnit),
  ),
  MasterGainTarget() => gainReadout(normalized),
  BackingLevelTarget() => gainReadout(target.toDomain(normalized)),
  InstrumentParamTarget() => '${target.toDomain(normalized).round()}%',
  OwnedPanTarget() => routingPlacementLabel(l10n, target.toDomain(normalized)),
};

String _decayReadout(AppLocalizations l10n, int percent) => percent == 0
    ? '${l10n.loopDecayOff} · ${l10n.loopDecayKeep}'
    : l10n.loopDecayPercent(percent);

String _lengthReadout(AppLocalizations l10n, int bars) =>
    bars == 0 ? l10n.loopLengthAuto : l10n.lengthPresetBars(bars);

/// The four Hear click choices in the same words as the Loop settings row.
String clickModeReadout(AppLocalizations l10n, ClickMode mode) =>
    switch (mode) {
      ClickMode.off => l10n.loopClickOff,
      ClickMode.recFirst => l10n.loopClickFirst,
      ClickMode.rec => l10n.loopClickRecording,
      ClickMode.playRec => l10n.loopClickAlways,
    };

/// The same seven musical choices offered by Loop settings.
String recordTimingReadout(AppLocalizations l10n, RecordTiming timing) =>
    switch (timing) {
      RecordTiming.immediately => l10n.loopTimingImmediately,
      RecordTiming.loopStart => l10n.loopTimingLoopStart,
      RecordTiming.bar => l10n.loopTimingBar,
      RecordTiming.half => l10n.loopTimingHalf,
      RecordTiming.quarter => l10n.loopTimingQuarter,
      RecordTiming.eighth => l10n.loopTimingEighth,
      RecordTiming.sixteenth => l10n.loopTimingSixteenth,
    };
