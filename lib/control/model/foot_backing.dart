import 'package:backing_repository/backing_repository.dart'
    show BackingTransport;
import 'package:equatable/equatable.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/pedal_led_map.dart';

/// The Backing face (SEG-60): which file each track pedal stands for and what
/// the other pedals do now. One value for the foot, the lights and the
/// screen. It leaves the position out, so it stays equal while a file plays.
class FootBackingProjection extends Equatable {
  /// Projects [backing] with [page] in view; a page past the end shows the
  /// last one.
  new(BackingState backing, {int page = 0})
    : items = backing.prepared,
      selected = backing.selectedItem?.digest,
      loaded = backing.player.loaded,
      loading = backing.player.loading,
      reloading =
          backing.player.loading != null &&
          backing.player.loading == backing.loaded?.digest,
      transport = backing.player.transport,
      missing = backing.missing,
      page = page.clamp(0, pagesOf(backing.prepared.length) - 1);

  /// Files to a page: one for each track pedal.
  static const int pageSize = 4;

  /// How far a held Undo or Clear moves.
  static const Duration jump = Duration(seconds: 10);

  /// How many pages [count] files fill; an empty list has one.
  static int pagesOf(int count) =>
      count == 0 ? 1 : (count + pageSize - 1) ~/ pageSize;

  /// The page the selected file is on, or the loaded one's with none
  /// selected.
  static int pageOfSelection(BackingState backing) {
    final digest = backing.selected ?? backing.loaded?.digest;
    final index = backing.prepared.indexWhere((item) => item.digest == digest);
    return index < 0 ? 0 : index ~/ pageSize;
  }

  /// The session's files, in order.
  final List<BackingItem> items;

  /// The selected file's digest, or null.
  final String? selected;

  /// The digest of the file the player holds, or null.
  final String? loaded;

  /// The digest of the file being read, or null.
  final String? loading;

  /// Whether [loading] is the player's own file, read again after the audio
  /// interface changed: a Play then waits for it.
  final bool reloading;

  /// Stopped, playing or paused.
  final BackingTransport transport;

  /// Digests of the files that cannot be played.
  final Set<String> missing;

  /// The page in view.
  final int page;

  /// How many pages there are.
  int get pageCount => pagesOf(items.length);

  /// Whether the loaded file sounds.
  bool get playing => transport == BackingTransport.playing;

  /// Whether Rec/Play would replace a file in the player with another one.
  bool get playsSelected =>
      loaded != null && selected != null && selected != loaded;

  /// Whether Rec/Play would pause.
  bool get pauses => playing && selected == loaded;

  /// The file [button] stands for, or null.
  BackingItem? itemOf(PedalButton button) {
    final slot = button.index - PedalButton.track1.index;
    if (slot < 0 || slot >= pageSize) return null;
    final index = page * pageSize + slot;
    return index < items.length ? items[index] : null;
  }

  /// Whether [item] can be selected and played.
  bool available(BackingItem item) => !missing.contains(item.digest);

  /// The nearest file that can be played, [by] one step at a time from the
  /// selected one; null at the end of the list. With none selected it is the
  /// first one.
  BackingItem? neighbour(int by) {
    final from = items.indexWhere((item) => item.digest == selected);
    if (from < 0) return by < 0 ? null : items.where(available).firstOrNull;
    for (var i = from + by; i >= 0 && i < items.length; i += by) {
      if (available(items[i])) return items[i];
    }
    return null;
  }

  /// The commands of [button]'s press and Hold. The track pedals and Bank's
  /// press belong to the face alone, and Mode is Exit.
  static ({ControlCommand? press, ControlCommand? hold}) commandsOf(
    PedalButton button,
  ) => switch (button) {
    PedalButton.recPlay => (press: ControlCommand.backingPlay, hold: null),
    PedalButton.stop => (press: ControlCommand.backingStop, hold: null),
    PedalButton.undo => (
      press: ControlCommand.backingPrevious,
      hold: ControlCommand.backingRewind,
    ),
    PedalButton.clear => (
      press: ControlCommand.backingNext,
      hold: ControlCommand.backingForward,
    ),
    PedalButton.bank => (press: null, hold: ControlCommand.backingEnd),
    _ => (press: null, hold: null),
  };

  /// Whether [command] would do anything now.
  bool can(ControlCommand command) => switch (command) {
    ControlCommand.backingPlay =>
      selected != null &&
          (selected == loaded ||
              (loading != selected || reloading) &&
                  !missing.contains(selected)),
    ControlCommand.backingStop => loaded != null || loading != null,
    ControlCommand.backingPrevious => neighbour(-1) != null,
    ControlCommand.backingNext => neighbour(1) != null,
    ControlCommand.backingRewind ||
    ControlCommand.backingForward => loaded != null,
    ControlCommand.backingEnd => true,
    _ => false,
  };

  /// Whether [button]'s press does something now.
  bool pressable(PedalButton button) {
    if (button == PedalButton.mode) return true;
    if (button == PedalButton.bank) return pageCount > 1;
    if (itemOf(button) case final item?) return available(item);
    final press = commandsOf(button).press;
    return press != null && can(press);
  }

  /// Whether [button]'s Hold does something now.
  bool holdable(PedalButton button) {
    if (items.isEmpty && loaded == null) return false;
    final hold = commandsOf(button).hold;
    return hold != null && can(hold);
  }

  /// The pedal lights: Rec/Play and the file's pedal while it plays, the
  /// selected file's pedal, and Bank past the first page. Mode is always lit.
  Map<PedalButton, PedalLedState> get lights => {
    if (playing) PedalButton.recPlay: PedalLedState.playing,
    if (page > 0) PedalButton.bank: PedalLedState.laterBank,
    for (final button in PedalButton.values)
      if (itemOf(button) case final item?)
        if (playing && item.digest == loaded)
          button: PedalLedState.playing
        else if (item.digest == selected)
          button: PedalLedState.selected,
  };

  @override
  List<Object?> get props => [
    items,
    selected,
    loaded,
    loading,
    reloading,
    transport,
    missing,
    page,
  ];
}
