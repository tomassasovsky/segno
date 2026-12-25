import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';

/// The accepted Transpose action vocabulary (Penpot 11 Performance ·
/// Transpose), shared by display and dispatch.
enum FootTransposeAction {
  /// Advance recording on the normal transport cursor.
  recordPlay,

  /// Turn every track's Transpose off, stored pitches kept, or back on.
  toggleBypass,

  /// Stop recorded tracks; the pitches are kept.
  stop,

  /// Return to normal Tracks; the pitches are kept.
  exit,

  /// Select the slot's track, or take it out of the selection.
  toggleTrack,

  /// Lower the selected tracks one semitone.
  lower,

  /// Raise the selected tracks one semitone.
  raise,

  /// Return the selected tracks to their recorded pitch.
  reset,

  /// Show the other four tracks; the selection spans both banks.
  nextBank,
}

/// Why a Transpose change reached no track.
enum FootTransposeRefusal {
  /// Every target is empty.
  empty,

  /// A target is already at the limit in that direction, so none moved.
  limit,

  /// A target records, is armed or launching, or the engine refused.
  busy,
}

/// One physical pedal's semantics; Control alone supplies gesture timing. A
/// pedal with a [hold] runs its [press] on release, the others on contact.
class FootTransposePedal {
  /// Creates one static role in the accepted ten-pedal layout.
  const new(this.press, {this.hold, this.slot});

  /// Short action.
  final FootTransposeAction press;

  /// Configured-threshold action, consuming the later short release.
  final FootTransposeAction? hold;

  /// Visible track slot, resolved against the bank when the action fires.
  final int? slot;
}

/// What a track's Transpose is doing with its stored pitch.
enum TransposeStatus {
  /// The stored pitch is the one heard.
  sounding,

  /// Transpose is bypassed: the pitch is stored, the recorded one is heard.
  bypassed,

  /// The render is on its way; the recorded pitch is heard until it lands.
  pending,

  /// The render was given up: the recorded pitch stays.
  refused,
}

/// [track]'s status while Transpose is [bypassed] or not. A track at its
/// recorded pitch always sounds as stored.
TransposeStatus transposeStatusOf(Track track, {required bool bypassed}) {
  final (:stored, :effective) = track.transpose;
  if (stored == 0) return TransposeStatus.sounding;
  if (bypassed) return TransposeStatus.bypassed;
  if (stored == effective) return TransposeStatus.sounding;
  return track.transposeRefused
      ? TransposeStatus.refused
      : TransposeStatus.pending;
}

/// [semitones] as the face and the marker print it: `+2`, `−3`, `0`.
String transposeFigure(int semitones) => switch (semitones) {
  0 => '0',
  < 0 => '−${-semitones}',
  _ => '+$semitones',
};

/// Whether Record / Play starts or closes a take on the [cursor] track, so it
/// acts as the foot lands, like in every mode, and offers no Hold: a take's
/// ends are where the player steps. On a recorded track its Hold bypasses
/// Transpose, so the tap waits for the release.
bool transposeRecordsOnContact(LooperState looper, int cursor) {
  final track = looper.tracks
      .where((track) => track.channel == cursor)
      .firstOrNull;
  return track == null || !track.hasContent || track.isCapturing;
}

/// Transient Transpose selection; the pitches live in the engine and the
/// visible bank is the shared rig bank.
class FootTransposeSelection extends Equatable {
  /// Creates the local Transpose selection.
  const new({this.channels = const {}});

  /// The selected tracks' channels, in both banks.
  final Set<int> channels;

  @override
  List<Object?> get props => [channels];
}

/// One track's published pitch.
class FootTransposeTrack extends Equatable {
  /// Creates a read of the current repository facts.
  const new({
    required this.channel,
    required this.available,
    required this.stored,
    required this.status,
    required this.busy,
  });

  /// Absolute zero-based channel.
  final int channel;

  /// Whether the track holds recorded material.
  final bool available;

  /// The pitch the player set, in semitones.
  final int stored;

  /// What is heard of it.
  final TransposeStatus status;

  /// Whether the track records, overdubs, is armed or launching: the engine
  /// refuses a change now.
  final bool busy;

  @override
  List<Object?> get props => [channel, available, stored, status, busy];
}

/// Shared semantic read model for captions, touch and physical feedback.
class FootTransposeProjection extends Equatable {
  /// Creates a complete projection.
  const new({
    required this.selection,
    required this.bank,
    required this.tracks,
    required this.bypassed,
  });

  /// Selection normalized against the current tracks.
  final FootTransposeSelection selection;

  /// Shared rig bank (0 = tracks 1–4, 1 = tracks 5–8).
  final int bank;

  /// All eight tracks, so the overview spans both banks.
  final List<FootTransposeTrack> tracks;

  /// Whether every track's Transpose is off, its pitch stored.
  final bool bypassed;

  /// The furthest a track moves either way, in semitones.
  static const limit = 12;

  /// One role table drives captions, dispatch and physical LEDs.
  static const pedalRoles = <PedalButton, FootTransposePedal>{
    PedalButton.recPlay: FootTransposePedal(
      FootTransposeAction.recordPlay,
      hold: FootTransposeAction.toggleBypass,
    ),
    PedalButton.stop: FootTransposePedal(FootTransposeAction.stop),
    PedalButton.mode: FootTransposePedal(FootTransposeAction.exit),
    PedalButton.undo: FootTransposePedal(
      FootTransposeAction.lower,
      hold: FootTransposeAction.reset,
    ),
    PedalButton.clear: FootTransposePedal(
      FootTransposeAction.raise,
      hold: FootTransposeAction.reset,
    ),
    PedalButton.bank: FootTransposePedal(FootTransposeAction.nextBank),
    PedalButton.track1: FootTransposePedal(
      FootTransposeAction.toggleTrack,
      slot: 0,
    ),
    PedalButton.track2: FootTransposePedal(
      FootTransposeAction.toggleTrack,
      slot: 1,
    ),
    PedalButton.track3: FootTransposePedal(
      FootTransposeAction.toggleTrack,
      slot: 2,
    ),
    PedalButton.track4: FootTransposePedal(
      FootTransposeAction.toggleTrack,
      slot: 3,
    ),
  };

  /// The absolute track channel shown in visible [slot].
  int channelAt(int slot) => bank * 4 + slot;

  /// The track shown in visible [slot].
  FootTransposeTrack trackAt(int slot) => tracks[channelAt(slot)];

  /// Whether a press or a hold of [button] does something now: the screen's
  /// card and the pedal's light both read it. Rec/Play and Stop do their
  /// looper jobs here ([usablePedals]).
  bool usable(PedalButton button) => switch (pedalRoles[button]!) {
    FootTransposePedal(:final slot?) => trackAt(slot).available,
    // With no loop selected there is no pitch to move.
    FootTransposePedal(
      press: FootTransposeAction.lower || FootTransposeAction.raise,
    ) =>
      selected.isNotEmpty,
    _ => true,
  };

  /// The selected tracks, in channel order.
  List<FootTransposeTrack> get selected => [
    for (final track in tracks)
      if (selection.channels.contains(track.channel)) track,
  ];

  /// Whether a selected track is already as far as it goes in the direction
  /// of [delta], so that step moves none of them.
  bool atLimit(int delta) =>
      selected.any((track) => (track.stored + delta).abs() > limit);

  @override
  List<Object?> get props => [selection, bank, tracks, bypassed];
}

/// Projects the published pitches; meters never enter equality. An empty
/// track has no pitch to change, so it leaves the selection.
FootTransposeProjection projectFootTranspose(
  LooperState looper,
  FootTransposeSelection selection, {
  required int bank,
}) {
  FootTransposeTrack read(int channel) {
    final track = looper.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    if (track == null || !track.hasContent) {
      return FootTransposeTrack(
        channel: channel,
        available: false,
        stored: 0,
        status: TransposeStatus.sounding,
        busy: false,
      );
    }
    return FootTransposeTrack(
      channel: channel,
      available: true,
      stored: track.transpose.stored,
      status: transposeStatusOf(track, bypassed: looper.transposeBypass),
      busy: track.isCapturing || track.pending || track.pendingLaunch != null,
    );
  }

  final tracks = [for (var channel = 0; channel < 8; channel++) read(channel)];
  return FootTransposeProjection(
    selection: FootTransposeSelection(
      channels: {
        for (final channel in selection.channels)
          if (channel >= 0 && channel < 8 && tracks[channel].available) channel,
      },
    ),
    bank: bank.clamp(0, 1),
    tracks: List.unmodifiable(tracks),
    bypassed: looper.transposeBypass,
  );
}
