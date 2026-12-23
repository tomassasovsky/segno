import 'package:bloc/bloc.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:settings_repository/settings_repository.dart';

part 'console_facts_state.dart';

/// Reads what the appliance knows about itself, and runs the one housekeeping
/// action that changes it.
///
/// Read-mostly, and provided app-wide rather than by the face: the facts are
/// about the box, not about a screen, and the About tab must not be the only
/// thing that can ask. [load] runs on create; the Storage face re-reads on
/// open, because a USB stick may have arrived since.
class ConsoleFactsCubit({
  required ConsoleFactsRepository facts,
  required final SettingsRepository _settings,
}) extends Cubit<ConsoleFactsState> {
  /// Creates a [ConsoleFactsCubit].
  this
    : super(
        ConsoleFactsState(
          supported: facts.isSupported,
          canDeleteCaptures: facts.canDeleteCaptures,
        ),
      );

  final ConsoleFactsRepository _facts = facts;

  /// Reads the disk, the box's own facts and the export destination.
  ///
  /// Safe to call repeatedly — the Storage face calls it every time it opens.
  /// Reports [ConsoleFactsStatus.failed] rather than throwing: a face that
  /// cannot read the disk says so, and there is nothing above it to catch.
  /// The last delete's result goes with it: that belonged to the visit it was
  /// asked on.
  Future<void> load() async {
    emit(state.copyWith(actionFailed: false, clearDeletedCaptures: true));
    await _read();
  }

  Future<void> _read() async {
    emit(state.copyWith(status: ConsoleFactsStatus.loading));
    try {
      final storage = await _facts.storage();
      final facts = await _facts.facts();
      // Keyed off the serial, so a settings store carried to a second console
      // does not arrive claiming to be the first one.
      final given = facts.serial.isEmpty
          ? null
          : await _settings.loadConsoleName(facts.serial);
      if (isClosed) return;
      emit(
        state.copyWith(
          status: ConsoleFactsStatus.ready,
          storage: storage,
          facts: facts,
          givenName: given ?? '',
        ),
      );
    } on Object {
      if (!isClosed) emit(state.copyWith(status: ConsoleFactsStatus.failed));
    }
  }

  /// Deletes captures older than [days] and then **re-reads** the disk.
  ///
  /// The only write this cubit makes, and it does not model its own effect:
  /// what the face shows afterwards is measured, not the figures it held minus
  /// what the delete claimed to remove.
  ///
  /// How many went is kept in [ConsoleFactsState.deletedCaptures], so ten
  /// deleted and none deleted do not look the same.
  Future<void> deleteCapturesOlderThan(int days) async {
    emit(
      state.copyWith(
        busy: true,
        actionFailed: false,
        clearDeletedCaptures: true,
      ),
    );
    try {
      final deleted = await _facts.deleteCapturesOlderThan(days);
      if (isClosed) return;
      emit(state.copyWith(busy: false, deletedCaptures: deleted));
      await _read();
    } on Object {
      // The ACTION failed, not the read: the figures already on screen were
      // measured and are still true.
      if (!isClosed) emit(state.copyWith(busy: false, actionFailed: true));
    }
  }

  /// Names this console.
  ///
  /// A no-op on a build with no serial to hang the name off — which is also a
  /// build whose About face draws no name row, so nothing can call it there.
  /// An empty [name] hands the box back the name it shipped with, rather than
  /// storing a blank one the next reader has to know to ignore.
  Future<void> rename(String name) async {
    final serial = state.facts.serial;
    if (serial.isEmpty) return;
    final trimmed = name.trim();
    // The store first, the screen second. Emitting optimistically and then
    // awaiting would leave a face showing a name the store refused — the one
    // failure mode a rename has, and the one this face has nowhere to report.
    // A write that throws leaves the old name up, which is the truth.
    try {
      if (trimmed.isEmpty) {
        await _settings.clearConsoleName(serial);
      } else {
        await _settings.saveConsoleName(serial, trimmed);
      }
    } on Object {
      return;
    }
    if (!isClosed) emit(state.copyWith(givenName: trimmed));
  }
}
