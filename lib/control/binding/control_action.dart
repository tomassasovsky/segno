/// The SHARED action catalogue: everything a control surface can be asked to
/// do, named once.
///
/// One vocabulary, three pickers. The built-in footswitch setup, the external
/// pedal setup and MIDI Learn all list the same entries, so a performer who
/// learns "Selected track · Mute" on the plate finds the same words — and the
/// same behaviour — on a jack and on a controller. The alternative, a picker
/// per surface, is how three surfaces end up meaning three different things by
/// one label.
///
/// ## What is in it, and what is not yet
///
/// The catalogue lists what the rig can actually DO. An entry whose operation
/// is not wired would be a control that reads as assigned and stomps as
/// nothing, which is worse than an absent one — so the performance operations
/// not wired to a control yet are absent here, and the part that wires each
/// one adds its entries with it. Bounce is in as its mode, and Backing as its
/// mode and its commands. Reverse, Fade, Transpose, Multiply and Divide are in
/// (see [TrackOperation]), and Speed is in as [ControlCommand]s.
/// [ControlActionGroup] carries the accepted headings,
/// including the ones no entry sits under yet, so a later part adds actions
/// rather than re-deciding the shape of the picker.
///
/// ## Identity
///
/// [ControlAction.key] is the stable, byte-exact string a binding stores —
/// never a label. Renaming what a picker row SAYS can never re-point an
/// assignment, and a key that no longer parses reads as a broken assignment
/// (which the surface offers to change or remove) rather than silently
/// binding to whatever now carries that name.
library;

import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart'
    show maxMappingNotes;
import 'package:looper_repository/looper_repository.dart' show SpeedFactor;
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// The heading a catalogue entry is listed under.
///
/// The accepted grouping, in the accepted order. Groups with no entries yet
/// are listed anyway — their parts fill them — and a picker simply skips an
/// empty one.
enum ControlActionGroup {
  /// Modes and whole-rig functions.
  functions,

  /// Loop transport commands.
  transport,

  /// Whole loop modes (Multi, Sync, Song, Band, Free). Empty until the part
  /// that makes loop-mode changes safe from a footswitch.
  loopModes,

  /// Operations on whatever track is selected when the control fires.
  selected,

  /// Operations on one named track, whatever is selected.
  fixed,

  /// Operations on all eight tracks at once.
  allTracks,

  /// The track pedals themselves, and the bank.
  tracks,

  /// Whole-rig FX commands. FX activation itself is assigned on its own
  /// surface (Pedal assignments); this group holds the sweeps that used to
  /// live on the FX-mode Stop (#1229).
  fx,

  /// Backing-track playback (SEG-60).
  backing,

  /// Session commands: New session and Save.
  sessions,

  /// The songs of the set being played (SEG-309).
  setlist,

  /// The instrument the keyboard plays, and each instrument's button notes
  /// and sustain (#1197).
  instruments,
}

/// Which track a catalogue action acts on.
///
/// Resolved ONCE, at dispatch. A [SelectedTrackScope] action fires on whatever
/// the cursor holds at the moment the foot commits, and a [FixedTrackScope]
/// one never follows the bank — "Track 3 · Clear" means track 3 from either
/// bank, which is the whole point of naming it.
sealed class ActionScope extends Equatable {
  const new();

  /// Parses a scope [token] back, or `null` when it names nothing.
  static ActionScope? tryParse(String token) {
    if (token == 'selected') return const SelectedTrackScope();
    if (token == 'all') return const AllTracksScope();
    final channel = int.tryParse(token);
    if (channel == null) return null;
    if (channel < 0 || channel >= PedalStateFrame.trackCount) return null;
    if ('$channel' != token) return null;
    return FixedTrackScope(channel);
  }

  /// The key fragment this scope contributes.
  String get token;

  /// The group an operation with this scope is listed under.
  ControlActionGroup get group;
}

/// Whatever track is selected when the action fires.
final class SelectedTrackScope extends ActionScope {
  /// Creates a [SelectedTrackScope].
  const new();

  @override
  String get token => 'selected';

  @override
  ControlActionGroup get group => ControlActionGroup.selected;

  @override
  List<Object?> get props => const [];
}

/// All eight tracks, in one edit.
final class AllTracksScope extends ActionScope {
  /// Creates an [AllTracksScope].
  const new();

  @override
  String get token => 'all';

  @override
  ControlActionGroup get group => ControlActionGroup.allTracks;

  @override
  List<Object?> get props => const [];
}

/// One named track, independent of the bank and of the selection.
final class FixedTrackScope extends ActionScope {
  /// Creates a [FixedTrackScope] on [channel] (zero-based).
  const new(this.channel);

  /// The track this scope names.
  final int channel;

  @override
  String get token => '$channel';

  @override
  ControlActionGroup get group => ControlActionGroup.fixed;

  @override
  List<Object?> get props => [channel];
}

/// The per-track operations a control can drive directly, without entering a
/// mode first.
enum TrackOperation {
  /// Mute or unmute the track.
  mute('mute'),

  /// Solo or unsolo the track.
  solo('solo'),

  /// Play the track again if it is stopped (SEG-201).
  play('play'),

  /// Stop the track: now, at its end or faded out, as Track stop says.
  stop('stop'),

  /// Erase the track's audio (recoverable through the clear restore point).
  clear('clear'),

  /// Undo the track's latest audio edit.
  undo('undo'),

  /// Redo the track's latest undone audio edit.
  redo('redo'),

  /// Fade the track out, or back in, at its effective Fade duration.
  fade('fade'),

  /// Turn the track's playback direction around at its current position.
  reverse('reverse'),

  /// Raise the track one semitone, its timing unchanged (#1179).
  transposeUp('transpose-up'),

  /// Lower the track one semitone.
  transposeDown('transpose-down'),

  /// Remove the track's newest overdub layer; Undo puts it back.
  peel('peel'),

  /// Double the track's length by repeating it: Multiply (#1168).
  multiply('multiply'),

  /// Keep the first half of the track: Divide (#1168).
  divideFirstHalf('divide-first'),

  /// Keep the last half of the track: Divide (#1168).
  divideLastHalf('divide-last');

  new(this.token);

  /// The key fragment this operation contributes.
  final String token;

  /// Parses a [token] back to an operation, or `null`.
  static TrackOperation? fromToken(String token) {
    for (final value in values) {
      if (value.token == token) return value;
    }
    return null;
  }

  /// The semitones a Transpose operation moves a track by, or null for
  /// every other operation.
  int? get transposeStep => switch (this) {
    TrackOperation.transposeUp => 1,
    TrackOperation.transposeDown => -1,
    _ => null,
  };

  /// Whether this operation may be applied to every track at once.
  ///
  /// Clear may not: erasing the whole rig is [ControlCommand.clearAll], ONE
  /// grouped edit with one undo, and eight separate clears would leave eight
  /// undo steps behind a single stomp. Peel may not for the same reason:
  /// eight edits with eight undo steps behind one stomp. Neither may Multiply
  /// and Divide: eight length edits behind one stomp leave eight undo steps
  /// too, and most rigs would refuse several of them (#1168). Playing them
  /// all is [ControlCommand.playAll], and Stop is one track's.
  bool get allowsAllTracks => switch (this) {
    TrackOperation.play ||
    TrackOperation.stop ||
    TrackOperation.clear ||
    TrackOperation.peel ||
    TrackOperation.multiply ||
    TrackOperation.divideFirstHalf ||
    TrackOperation.divideLastHalf => false,
    _ => true,
  };
}

/// The whole-rig commands a control can drive.
enum ControlCommand {
  /// The Record / Play transport action for the current mode.
  recordPlay('command:record-play'),

  /// The Stop action for the current mode.
  stop('command:stop'),

  /// Unmute and play every track that holds audio (SEG-201).
  playAll('command:play-all'),

  /// Undo the latest audio edit on the selected track.
  undo('command:undo'),

  /// Redo the latest undone audio edit on the selected track.
  redo('command:redo'),

  /// Clear every track, as one grouped edit with one undo.
  clearAll('command:clear-all'),

  /// Stop tracks and backing and end existing effect tails.
  cutSound('command:cut-sound'),

  /// Arm or finish a performance recording.
  recordPerformance('command:record-performance'),

  /// Set the tempo from successive taps.
  tapTempo('command:tap-tempo'),

  /// Turn off every Track-stage chain that has effects — the former FX-mode
  /// Stop panic, now assignable to any control (#1229).
  trackFxOff('command:track-fx-off'),

  /// Turn every Track-stage chain on, the empties included — the former
  /// FX-mode Stop hold.
  trackFxOn('command:track-fx-on'),

  /// Switch the track bank A / B.
  nextBank('bank:next'),

  /// Save the outgoing session and start an empty session (#1229, #1910).
  newLoop('command:new-loop'),

  /// Save the live rig to the open session, or under the next automatic
  /// name when none is open (#1910).
  saveSession('session:save'),

  /// Play every recorded track at half speed, an octave down (#1179).
  speedHalf('speed:half'),

  /// Play every recorded track at its recorded speed.
  speedNormal('speed:normal'),

  /// Play every recorded track at double speed, an octave up.
  speedDouble('speed:double'),

  /// Play every recorded track at four times the speed.
  speedFourfold('speed:fourfold'),

  /// Play every recorded track at eight times the speed.
  speedEightfold('speed:eightfold'),

  /// Play or pause the backing file, or play the one just selected (SEG-60).
  backingPlay('backing:play'),

  /// Stop the backing and go back to its start.
  backingStop('backing:stop'),

  /// Select the backing file before the selected one.
  backingPrevious('backing:previous'),

  /// Select the backing file after the selected one.
  backingNext('backing:next'),

  /// Move the loaded backing file ten seconds back.
  backingRewind('backing:rewind'),

  /// Move the loaded backing file ten seconds on.
  backingForward('backing:forward'),

  /// Change what happens at the end of the file: Stop, Repeat, Next.
  backingEnd('backing:end'),

  /// Open the next song of the set (SEG-309): once the loops stop, or at once
  /// when none plays. The same press again takes a waiting song back.
  songNext('song:next'),

  /// Open the song before the one now, as [songNext] does.
  songPrevious('song:previous'),

  /// Have the keyboard play the instrument after the one it plays (SEG-308).
  instrumentNext('instrument:next'),

  /// Have the keyboard play the instrument before the one it plays.
  instrumentPrevious('instrument:previous');

  new(this.key);

  /// The whole key for this command. Spelled out per member rather than
  /// derived from the member name, because the accepted catalogue does not
  /// prefix the bank with `command:` and a vocabulary shared across three
  /// surfaces has to match it exactly.
  final String key;

  /// The factor a Speed command sets, or `null` for every other command.
  SpeedFactor? get speedFactor => switch (this) {
    ControlCommand.speedHalf => SpeedFactor.half,
    ControlCommand.speedNormal => SpeedFactor.normal,
    ControlCommand.speedDouble => SpeedFactor.twice,
    ControlCommand.speedFourfold => SpeedFactor.fourfold,
    ControlCommand.speedEightfold => SpeedFactor.eightfold,
    _ => null,
  };

  /// Parses a [key] back to a command, or `null`.
  static ControlCommand? fromKey(String key) {
    for (final value in values) {
      if (value.key == key) return value;
    }
    return null;
  }
}

/// One entry in the catalogue: something a control can be assigned to do.
sealed class ControlAction extends Equatable {
  /// Creates a [ControlAction].
  const new();

  /// Parses a stored [key] back to an action, or `null` when it names
  /// nothing this build can do.
  ///
  /// Never throws. Assignments cross app restarts, session bundles and USB
  /// backups as bare strings, so a key from a newer build — or a hand-edited
  /// one — degrades to an assignment the surface shows as broken, never to a
  /// crash and never to a different action that happens to sort nearby.
  static ControlAction? tryParse(String key) {
    final command = ControlCommand.fromKey(key);
    if (command != null) return CommandAction(command);
    final parts = key.split(':');
    if (parts.length < 2) return null;
    switch (parts.first) {
      case 'mode':
        if (parts.length != 2) return null;
        final mode = _modeFromToken(parts[1]);
        return mode == null ? null : ModeAction(mode);
      case 'track':
        if (parts.length != 2) return null;
        final channel = _channel(parts[1]);
        return channel == null ? null : TrackPedalAction(channel);
      case 'select-track':
        if (parts.length != 2) return null;
        final channel = _channel(parts[1]);
        return channel == null ? null : SelectTrackAction(channel);
      case 'direct':
        if (parts.length != 3) return null;
        final operation = TrackOperation.fromToken(parts[1]);
        if (operation == null) return null;
        final scope = ActionScope.tryParse(parts[2]);
        if (scope == null) return null;
        // The same rule the catalogue is built under, enforced on the way in
        // too: a stored `direct:clear:all` is not a clear-all by another
        // name, it is a key no build ever wrote.
        if (scope is AllTracksScope && !operation.allowsAllTracks) return null;
        return TrackOperationAction(operation: operation, scope: scope);
      case 'instrument':
        return InstrumentAction._tryParse(parts);
      default:
        return null;
    }
  }

  /// The stable key this action stores as (see the library doc).
  String get key;

  /// The heading this action is listed under.
  ControlActionGroup get group;

  static int? _channel(String token) {
    final channel = int.tryParse(token);
    if (channel == null) return null;
    if (channel < 0 || channel >= PedalStateFrame.trackCount) return null;
    if ('$channel' != token) return null;
    return channel;
  }

  static InteractionMode? _modeFromToken(String token) {
    for (final mode in InteractionMode.values) {
      if (ModeAction(mode).token == token) return mode;
    }
    return null;
  }
}

/// A saved action key this build cannot execute. It remains byte-exact so a
/// setup editor can show it as unavailable and let the user replace or remove
/// it without silently changing the assignment during a round trip.
final class UnavailableAction extends ControlAction {
  /// Creates an unavailable action with its original [key].
  const new(this.key);

  @override
  final String key;

  @override
  ControlActionGroup get group => ControlActionGroup.functions;

  @override
  List<Object?> get props => [key];
}

/// Enters an interaction mode, or leaves it when the rig is already in it.
///
/// One action rather than an enter/leave pair, because a foot has one switch:
/// the accepted design's `Exit` IS `mode:tracks`, which leaves any other mode
/// for the player's Record or Mute as MODE does, and every other mode action
/// doubles as its own way out. Nothing here can strand the performer in a
/// mode whose door they cannot find, which is the failure this shape exists
/// to prevent.
final class ModeAction extends ControlAction {
  /// Creates a [ModeAction] entering [mode].
  const new(this.mode);

  /// The mode this action enters.
  final InteractionMode mode;

  /// The key fragment [mode] contributes.
  ///
  /// Deliberately NOT [InteractionMode.token]: the persisted mode token is
  /// `record` for the mode the accepted catalogue calls `tracks`, and the two
  /// strings answer different questions — one is what a settings file stores,
  /// the other is what three assignment surfaces share.
  String get token => switch (mode) {
    InteractionMode.record => 'tracks',
    InteractionMode.mute => 'mute',
    InteractionMode.fx => 'fx',
    InteractionMode.custom => 'custom',
    InteractionMode.mixer => 'mixer',
    InteractionMode.fade => 'fade',
    InteractionMode.reverse => 'reverse',
    InteractionMode.speed => 'speed',
    InteractionMode.transpose => 'transpose',
    InteractionMode.quantize => 'quantize',
    InteractionMode.tempo => 'tempo',
    InteractionMode.bounce => 'bounce',
    InteractionMode.backing => 'backing',
    InteractionMode.peel => 'peel',
    InteractionMode.tuner => 'tuner',
    InteractionMode.multiply => 'multiply',
    InteractionMode.divide => 'divide',
    InteractionMode.sessions => 'sessions',
  };

  @override
  String get key => 'mode:$token';

  @override
  ControlActionGroup get group => ControlActionGroup.functions;

  @override
  List<Object?> get props => [mode];
}

/// Runs a whole-rig command.
final class CommandAction extends ControlAction {
  /// Creates a [CommandAction] running [command].
  const new(this.command);

  /// The command this action runs.
  final ControlCommand command;

  @override
  String get key => command.key;

  @override
  ControlActionGroup get group => switch (command) {
    ControlCommand.nextBank => ControlActionGroup.tracks,
    ControlCommand.trackFxOff ||
    ControlCommand.trackFxOn => ControlActionGroup.fx,
    ControlCommand.newLoop ||
    ControlCommand.saveSession => ControlActionGroup.sessions,
    ControlCommand.backingPlay ||
    ControlCommand.backingStop ||
    ControlCommand.backingPrevious ||
    ControlCommand.backingNext ||
    ControlCommand.backingRewind ||
    ControlCommand.backingForward ||
    ControlCommand.backingEnd => ControlActionGroup.backing,
    ControlCommand.songNext ||
    ControlCommand.songPrevious => ControlActionGroup.setlist,
    ControlCommand.instrumentNext ||
    ControlCommand.instrumentPrevious => ControlActionGroup.instruments,
    // Speed applies to every recorded track at once.
    _ when command.speedFactor != null => ControlActionGroup.allTracks,
    _ => ControlActionGroup.transport,
  };

  @override
  List<Object?> get props => [command];
}

/// Selects a track and advances its Record / Play — what a track footswitch
/// does, available to any control.
final class TrackPedalAction extends ControlAction {
  /// Creates a [TrackPedalAction] on [channel].
  const new(this.channel);

  /// The track this action drives.
  final int channel;

  @override
  String get key => 'track:$channel';

  @override
  ControlActionGroup get group => ControlActionGroup.tracks;

  @override
  List<Object?> get props => [channel];
}

/// Selects a track and does nothing else.
///
/// A separate named action from [TrackPedalAction] by the accepted design,
/// and not a variant of it: a control that only moves the cursor is what a
/// performer reaches for when the next stomp must land somewhere specific,
/// and one that also starts recording is the opposite of that.
final class SelectTrackAction extends ControlAction {
  /// Creates a [SelectTrackAction] on [channel].
  const new(this.channel);

  /// The track this action selects.
  final int channel;

  @override
  String get key => 'select-track:$channel';

  @override
  ControlActionGroup get group => ControlActionGroup.tracks;

  @override
  List<Object?> get props => [channel];
}

/// Runs one per-track operation on one scope.
final class TrackOperationAction extends ControlAction {
  /// Creates a [TrackOperationAction].
  const new({required this.operation, required this.scope});

  /// What to do.
  final TrackOperation operation;

  /// Which track (or tracks) to do it to.
  final ActionScope scope;

  @override
  String get key => 'direct:${operation.token}:${scope.token}';

  @override
  ControlActionGroup get group => scope.group;

  @override
  List<Object?> get props => [operation, scope];
}

/// How long an instrument action sounds for.
enum InstrumentHold {
  /// While the control is held down.
  held,

  /// From one press to the next.
  latch;

  static InstrumentHold? _fromToken(String token) =>
      values.where((hold) => hold.name == token).firstOrNull;
}

/// Plays an instrument, or holds its sustain, from a control (#1197).
///
/// It names the instrument by its id, never its slot, so a removed
/// instrument's assignment is unavailable and is never moved to whatever
/// takes its slot.
sealed class InstrumentAction extends ControlAction {
  const new({required this.instrument, required this.hold});

  /// Parses `instrument:<id>:notes:<n,n,…>:<hold>` or
  /// `instrument:<id>:sustain:<hold>`, already split into [parts].
  static InstrumentAction? _tryParse(List<String> parts) {
    if (parts.length < 4 || parts[1].isEmpty) return null;
    final hold = InstrumentHold._fromToken(parts.last);
    if (hold == null) return null;
    if (parts.length == 4 && parts[2] == 'sustain') {
      return InstrumentSustainAction(instrument: parts[1], hold: hold);
    }
    if (parts.length != 5 || parts[2] != 'notes') return null;
    final tokens = parts[3].split(',');
    if (tokens.length > maxMappingNotes) return null;
    final notes = <int>[];
    for (final token in tokens) {
      final note = int.tryParse(token);
      // One spelling per set of notes: ascending, each once.
      if (note == null ||
          '$note' != token ||
          note < 0 ||
          note > 127 ||
          (notes.isNotEmpty && note <= notes.last)) {
        return null;
      }
      notes.add(note);
    }
    return InstrumentNoteAction(instrument: parts[1], notes: notes, hold: hold);
  }

  /// The instrument's id.
  final String instrument;

  /// How long it sounds for.
  final InstrumentHold hold;

  @override
  ControlActionGroup get group => ControlActionGroup.instruments;
}

/// Plays a note or chord on an instrument.
final class InstrumentNoteAction extends InstrumentAction {
  /// Creates an [InstrumentNoteAction].
  const new({
    required super.instrument,
    required this.notes,
    required super.hold,
  });

  /// The notes, ascending. The assignment keeps them when the instrument's
  /// own button notes change.
  final List<int> notes;

  @override
  String get key =>
      'instrument:$instrument:notes:${notes.join(',')}:'
      '${hold.name}';

  @override
  List<Object?> get props => [instrument, notes, hold];
}

/// Holds an instrument's sustain, one contributor beside its MIDI pedal and
/// any other control's.
final class InstrumentSustainAction extends InstrumentAction {
  /// Creates an [InstrumentSustainAction].
  const new({required super.instrument, required super.hold});

  @override
  String get key => 'instrument:$instrument:sustain:${hold.name}';

  @override
  List<Object?> get props => [instrument, hold];
}

/// Whether [action] sounds only while its control is held down, so the
/// control must report both a press and a release.
bool soundsWhileHeld(ControlAction? action) =>
    action is InstrumentAction && action.hold == InstrumentHold.held;

/// What the catalogue offers for the instruments in [buttonNotes] (each
/// instrument's notes by its id): its notes and its sustain, While held or
/// Latch.
List<ControlAction> instrumentActions(Map<String, List<int>> buttonNotes) => [
  for (final MapEntry(key: instrument, value: notes)
      in buttonNotes.entries) ...[
    for (final hold in InstrumentHold.values)
      InstrumentNoteAction(instrument: instrument, notes: notes, hold: hold),
    for (final hold in InstrumentHold.values)
      InstrumentSustainAction(instrument: instrument, hold: hold),
  ],
];

/// The whole catalogue that does not depend on the rig, in picker order;
/// [instrumentActions] adds what the rig's instruments offer.
///
/// Built rather than hand-listed, so a track count or an operation added in
/// one place reaches every surface. The order within a group is the accepted
/// one: modes first, then the commands, then the per-track operations by
/// scope, then the track pedals themselves.
List<ControlAction> controlActionCatalogue() => [
  for (final mode in InteractionMode.values) ModeAction(mode),
  for (final command in ControlCommand.values) CommandAction(command),
  for (final scope in _scopes())
    for (final operation in TrackOperation.values)
      if (scope is! AllTracksScope || operation.allowsAllTracks)
        TrackOperationAction(operation: operation, scope: scope),
  for (var channel = 0; channel < PedalStateFrame.trackCount; channel++) ...[
    TrackPedalAction(channel),
    SelectTrackAction(channel),
  ],
];

/// Every action in [group], in catalogue order.
List<ControlAction> controlActionsIn(ControlActionGroup group) =>
    controlActionCatalogue().where((a) => a.group == group).toList();

/// The groups that actually have entries, in catalogue order — what a picker
/// draws its headings from.
List<ControlActionGroup> controlActionGroups() {
  final present = {for (final action in controlActionCatalogue()) action.group};
  return [
    for (final group in ControlActionGroup.values)
      if (present.contains(group)) group,
  ];
}

List<ActionScope> _scopes() => [
  const SelectedTrackScope(),
  const AllTracksScope(),
  for (var channel = 0; channel < PedalStateFrame.trackCount; channel++)
    FixedTrackScope(channel),
];
