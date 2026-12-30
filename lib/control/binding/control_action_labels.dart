import 'package:looper_repository/looper_repository.dart';
import 'package:segno/common/note_name.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// How the shared catalogue is NAMED, in one place.
///
/// Pure functions of the action and the localizations, so the picker row, the
/// assigned-value field and the Semantics announcement all say the same words.
/// Three spellings of one action would read as three different assignments.
///
/// [trackNames] is the rig's own naming, threaded in so a fixed-track action
/// reads `drums · Clear` rather than `Track 1 · Clear` (#526). [instruments]
/// is each instrument's name by its id (`ControlRig.instrumentNames`); one
/// that is not in it was removed, and the label says so.
String controlActionLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlAction action, {
  Map<String, String> instruments = const {},
}) => switch (action) {
  UnavailableAction(:final key) => l10n.actionUnavailable(key),
  ModeAction(:final mode) => _modeLabel(l10n, mode),
  CommandAction(:final command) => _commandLabel(l10n, command),
  TrackPedalAction(:final channel) => l10n.actionTrackPedal(
    l10n.trackName(trackNames, channel),
  ),
  SelectTrackAction(:final channel) => l10n.actionSelectTrack(
    l10n.trackName(trackNames, channel),
  ),
  TrackOperationAction(:final operation, :final scope) => l10n.actionScoped(
    _scopeLabel(l10n, trackNames, scope),
    _operationLabel(l10n, operation),
  ),
  InstrumentAction(:final instrument) => l10n.actionScoped(
    instruments[instrument] ?? l10n.bindingRemovedInstrument,
    instrumentActionLabel(l10n, action),
  ),
};

/// A short line on what [action] does, or null where its name says it.
String? controlActionDetail(AppLocalizations l10n, ControlAction action) =>
    switch (action) {
      ModeAction(:final mode) => switch (mode) {
        InteractionMode.record => l10n.actionHelpExit,
        InteractionMode.mute => l10n.actionHelpMuteMode,
        InteractionMode.fx => l10n.actionHelpFx,
        InteractionMode.custom => l10n.actionHelpCustom,
        InteractionMode.mixer => l10n.actionHelpMixer,
        InteractionMode.fade => l10n.actionHelpFadeMode,
        InteractionMode.bounce => l10n.actionHelpBounce,
        InteractionMode.peel => l10n.actionHelpPeel,
        InteractionMode.multiply => l10n.actionHelpMultiply,
        InteractionMode.divide => l10n.actionHelpDivide,
        InteractionMode.tempo => l10n.actionHelpTempo,
        InteractionMode.reverse ||
        InteractionMode.speed ||
        InteractionMode.transpose ||
        InteractionMode.quantize ||
        InteractionMode.backing ||
        InteractionMode.tuner ||
        InteractionMode.sessions => null,
      },
      CommandAction(:final command) => switch (command) {
        ControlCommand.playAll => l10n.actionHelpPlayAll,
        ControlCommand.cutSound => l10n.actionHelpCutSound,
        ControlCommand.recordPerformance => l10n.actionHelpRecordPerformance,
        ControlCommand.nextBank => l10n.actionHelpNextBank,
        ControlCommand.newLoop => l10n.actionHelpNewSession,
        ControlCommand.backingEnd => l10n.actionHelpBackingEnd,
        ControlCommand.songNext ||
        ControlCommand.songPrevious => l10n.actionHelpSong,
        ControlCommand.instrumentNext => l10n.actionHelpInstrumentNext,
        ControlCommand.instrumentPrevious => l10n.actionHelpInstrumentPrevious,
        _ => null,
      },
      TrackPedalAction() => l10n.actionHelpTrackPedal,
      TrackOperationAction(:final operation) => switch (operation) {
        TrackOperation.play => l10n.actionHelpPlayTrack,
        TrackOperation.stop => l10n.actionHelpStopTrack,
        TrackOperation.fade => l10n.actionHelpFade,
        TrackOperation.peel => l10n.actionHelpPeel,
        TrackOperation.multiply => l10n.actionHelpMultiply,
        TrackOperation.divideFirstHalf => l10n.actionHelpDivideFirst,
        TrackOperation.divideLastHalf => l10n.actionHelpDivideLast,
        _ => null,
      },
      InstrumentAction(hold: InstrumentHold.latch) => l10n.actionHelpLatch,
      InstrumentAction() || SelectTrackAction() || UnavailableAction() => null,
    };

/// The selected track as Custom's pedals name it: its channel, and whether
/// an Undo or a Redo there changes that track alone. After a Clear all, or a
/// Bounce that cleared its sources, they change others, so they name none.
typedef SelectedTrack = ({int channel, bool undoAlone, bool redoAlone});

/// The track at [cursor] as Custom's pedals name it.
SelectedTrack selectedTrackOf(LooperState looper, int cursor) => (
  channel: cursor,
  undoAlone: looper.undoIsTrackOnly(cursor),
  redoAlone: looper.redoIsTrackOnly(cursor),
);

/// How a pedal in Custom mode names [action] when it acts on the [selected]
/// track alone: `Stop GUITAR` (SEG-167). Null for every other action.
String? selectedTrackCommandLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  ControlAction action, {
  required SelectedTrack selected,
}) {
  if (action is! CommandAction) return null;
  final name = l10n.trackName(trackNames, selected.channel);
  return switch (action.command) {
    ControlCommand.recordPlay => l10n.selectedTrackRecordPlay(name),
    ControlCommand.stop => l10n.selectedTrackStop(name),
    ControlCommand.undo when selected.undoAlone => l10n.selectedTrackUndo(name),
    ControlCommand.redo when selected.redoAlone => l10n.selectedTrackRedo(name),
    _ => null,
  };
}

/// What [action] does, without its instrument's name: `C3 E3 · Latch`.
String instrumentActionLabel(AppLocalizations l10n, InstrumentAction action) =>
    l10n.actionScoped(
      switch (action) {
        InstrumentNoteAction(:final notes) => notes.map(noteName).join(' '),
        InstrumentSustainAction() => l10n.actionSustain,
      },
      switch (action.hold) {
        InstrumentHold.held => l10n.actionWhileHeld,
        InstrumentHold.latch => l10n.actionLatch,
      },
    );

/// What an unassigned gesture reads as.
String controlActionNone(AppLocalizations l10n) => l10n.actionNone;

/// The heading [group] is listed under.
String controlActionGroupLabel(
  AppLocalizations l10n,
  ControlActionGroup group,
) => switch (group) {
  ControlActionGroup.functions => l10n.actionGroupFunctions,
  ControlActionGroup.transport => l10n.actionGroupTransport,
  ControlActionGroup.loopModes => l10n.actionGroupLoopModes,
  ControlActionGroup.selected => l10n.actionGroupSelected,
  ControlActionGroup.fixed => l10n.actionGroupFixed,
  ControlActionGroup.allTracks => l10n.actionGroupAllTracks,
  ControlActionGroup.tracks => l10n.actionGroupTracks,
  ControlActionGroup.fx => l10n.actionGroupFx,
  ControlActionGroup.backing => l10n.actionGroupBacking,
  ControlActionGroup.sessions => l10n.actionGroupSessions,
  ControlActionGroup.setlist => l10n.actionGroupSetlist,
  ControlActionGroup.instruments => l10n.actionGroupInstruments,
};

/// What a Record / Play hold reads as.
String recordHoldLabel(AppLocalizations l10n, RecordHold hold) =>
    switch (hold) {
      RecordHold.none => l10n.actionNone,
      RecordHold.undoRecording => l10n.actionUndoRecording,
    };

/// What a track-switch hold reads as.
String trackHoldLabel(AppLocalizations l10n, TrackHold hold) => switch (hold) {
  TrackHold.none => l10n.actionNone,
  TrackHold.armOverdub => l10n.actionArmOverdub,
  TrackHold.clearTrack => l10n.actionClearTrack,
};

String _modeLabel(AppLocalizations l10n, InteractionMode mode) =>
    switch (mode) {
      // Not "Tracks": on a switch, the mode every other mode returns to is
      // the way OUT of wherever the foot is, and the accepted catalogue names
      // it for what the stomp does rather than for where it lands.
      InteractionMode.record => l10n.actionModeExit,
      InteractionMode.mute => l10n.actionModeMute,
      InteractionMode.fx => l10n.actionModeFx,
      InteractionMode.custom => l10n.actionModeCustom,
      InteractionMode.mixer => l10n.actionModeMixer,
      InteractionMode.fade => l10n.actionModeFade,
      InteractionMode.reverse => l10n.actionModeReverse,
      InteractionMode.speed => l10n.actionModeSpeed,
      InteractionMode.transpose => l10n.actionModeTranspose,
      InteractionMode.quantize => l10n.loopQuantizeTitle,
      InteractionMode.tempo => l10n.actionModeTempo,
      InteractionMode.bounce => l10n.actionModeBounce,
      InteractionMode.backing => l10n.actionModeBacking,
      InteractionMode.peel => l10n.actionModePeel,
      InteractionMode.tuner => l10n.actionModeTuner,
      InteractionMode.multiply => l10n.actionModeMultiply,
      InteractionMode.divide => l10n.actionModeDivide,
      InteractionMode.sessions => l10n.actionModeSessions,
    };

String _commandLabel(AppLocalizations l10n, ControlCommand command) =>
    switch (command) {
      ControlCommand.recordPlay => l10n.actionRecordPlay,
      ControlCommand.stop => l10n.actionStop,
      ControlCommand.playAll => l10n.actionPlayAll,
      ControlCommand.undo => l10n.actionUndo,
      ControlCommand.redo => l10n.actionRedo,
      ControlCommand.clearAll => l10n.actionClearAll,
      ControlCommand.cutSound => l10n.actionCutSound,
      ControlCommand.recordPerformance => l10n.actionRecordPerformance,
      ControlCommand.nextBank => l10n.actionNextBank,
      ControlCommand.tapTempo => l10n.actionTapTempo,
      ControlCommand.trackFxOff => l10n.actionTrackFxOff,
      ControlCommand.trackFxOn => l10n.actionTrackFxOn,
      ControlCommand.newLoop => l10n.actionNewLoop,
      ControlCommand.saveSession => l10n.actionSaveSession,
      ControlCommand.speedHalf => l10n.footSpeedHalf,
      ControlCommand.speedNormal => l10n.footSpeedNormal,
      ControlCommand.speedDouble => l10n.footSpeedDouble,
      ControlCommand.speedFourfold => l10n.footSpeedFourfold,
      ControlCommand.speedEightfold => l10n.footSpeedEightfold,
      ControlCommand.backingPlay => l10n.actionBackingPlay,
      ControlCommand.backingStop => l10n.actionBackingStop,
      ControlCommand.backingPrevious => l10n.actionBackingPrevious,
      ControlCommand.backingNext => l10n.actionBackingNext,
      ControlCommand.backingRewind => l10n.actionBackingRewind,
      ControlCommand.backingForward => l10n.actionBackingForward,
      ControlCommand.backingEnd => l10n.actionBackingEnd,
      ControlCommand.songNext => l10n.actionSongNext,
      ControlCommand.songPrevious => l10n.actionSongPrevious,
      ControlCommand.instrumentNext => l10n.actionInstrumentNext,
      ControlCommand.instrumentPrevious => l10n.actionInstrumentPrevious,
    };

String _operationLabel(AppLocalizations l10n, TrackOperation operation) =>
    switch (operation) {
      TrackOperation.mute => l10n.actionOperationMute,
      TrackOperation.solo => l10n.actionOperationSolo,
      TrackOperation.play => l10n.actionOperationPlay,
      TrackOperation.stop => l10n.actionOperationStop,
      TrackOperation.clear => l10n.actionOperationClear,
      TrackOperation.undo => l10n.actionOperationUndo,
      TrackOperation.fade => l10n.actionOperationFade,
      TrackOperation.redo => l10n.actionOperationRedo,
      TrackOperation.reverse => l10n.actionOperationReverse,
      TrackOperation.transposeUp => l10n.footTransposeUp,
      TrackOperation.transposeDown => l10n.footTransposeDown,
      TrackOperation.peel => l10n.actionOperationPeel,
      TrackOperation.multiply => l10n.actionOperationMultiply,
      TrackOperation.divideFirstHalf => l10n.actionOperationDivideFirstHalf,
      TrackOperation.divideLastHalf => l10n.actionOperationDivideLastHalf,
    };

String _scopeLabel(
  AppLocalizations l10n,
  List<String> trackNames,
  ActionScope scope,
) => switch (scope) {
  SelectedTrackScope() => l10n.actionScopeSelected,
  AllTracksScope() => l10n.actionScopeAllTracks,
  FixedTrackScope(:final channel) => l10n.trackName(trackNames, channel),
};
