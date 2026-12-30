import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/record_start.dart';

/// [bpm] as every screen writes it, or a dash with no tempo. Where the tempo is
/// changed it is [exact], with the hundredths it has; everywhere else it has at
/// most one decimal. It never ends in a zero after the point.
String tempoFigure(double bpm, {bool exact = false}) => bpm <= 0
    ? '—'
    : bpm.toStringAsFixed(exact ? 2 : 1).replaceFirst(RegExp(r'\.?0+$'), '');

/// What each count-in length is called, keyed by [kCountInBarOptions].
Map<int, String> countInLabels(AppLocalizations l10n) => {
  0: l10n.countInOffLabel,
  1: l10n.countInBarsLabel1,
  2: l10n.countInBarsLabel2,
  4: l10n.countInBarsLabel4,
};

/// Why the engine refused to clear the tempo, or null when [result] says no
/// more than that it did.
String Function(AppLocalizations l10n)? tempoClearRefusalReason(
  EngineResult result,
) => switch (result) {
  EngineResult.notReady => (l10n) => l10n.loopTempoClearRefusedBody,
  EngineResult.notRunning => (l10n) => l10n.loopTempoClearStopped,
  _ => null,
};

/// Why the engine refused a new tempo, or that it did when [result] says no
/// more.
String Function(AppLocalizations l10n) tempoRefusalReason(
  EngineResult result,
) => switch (result) {
  EngineResult.capacity => (l10n) => l10n.loopTempoTooSlow,
  EngineResult.externalClock => (l10n) => l10n.readoutPanelClock,
  EngineResult.notRunning => (l10n) => l10n.loopTempoStopped,
  _ => (l10n) => l10n.loopTempoRefused,
};

/// Why the tempo can't move, or what moving it does to the recorded loops;
/// null while it moves freely.
String? tempoLockLine(
  AppLocalizations l10n, {
  required bool clockOwns,
  required TempoFollowState follow,
}) => clockOwns
    ? l10n.readoutPanelClock
    : switch (follow) {
        TempoFollowState.free => null,
        TempoFollowState.retimes => l10n.readoutPanelRetimes,
        TempoFollowState.noGrid => l10n.readoutPanelNoGrid,
        TempoFollowState.noFollower => l10n.readoutPanelNoFollower,
        TempoFollowState.busy => l10n.readoutPanelBusy,
      };

/// What each Hear click choice is called, wherever it is offered or read.
String hearClickLabel(AppLocalizations l10n, ClickMode mode) => switch (mode) {
  ClickMode.off => l10n.loopClickOff,
  ClickMode.rec => l10n.loopClickRecording,
  ClickMode.recFirst => l10n.loopClickFirst,
  ClickMode.playRec => l10n.loopClickAlways,
};
