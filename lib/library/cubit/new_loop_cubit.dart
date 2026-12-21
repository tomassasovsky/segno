import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/library/application/eds_setup.dart';
import 'package:segno/session/new_loop_template.dart';

part 'new_loop_state.dart';

/// The New session sheet's choice of what the new session starts with
/// (#1513 D1), and, for Ed's setup, its sounds read and checked against the
/// effects budget before Start new session is offered (D3).
class NewLoopCubit({
  required final FxCatalogueRepository _catalogue,
  required final LooperRepository _looper,
}) extends Cubit<NewLoopState> {
  /// Creates the sheet's state, with Empty tracks chosen. Ed's setup's
  /// sounds are read from [_catalogue], and a template is checked against
  /// the effects budget on [_looper]'s live chains.
  this : super(const NewLoopState());

  /// Chooses [start]. Ed's setup reads its sounds the first time, and is
  /// checked against the budget each time it is chosen. Empty tracks never
  /// waits for them.
  Future<void> choose(NewLoopStart start) async {
    emit(state.copyWith(start: start));
    if (start != NewLoopStart.edsSetup) return;
    var template = state.template;
    if (template == null) {
      if (state.eds == EdsSetupStatus.loading) return;
      emit(state.copyWith(eds: EdsSetupStatus.loading));
      try {
        template = await loadEdsSetup(_catalogue);
      } on Object {
        // A sound that cannot be read is a missing one, not a load that
        // never ends.
        template = null;
      }
      if (isClosed) return;
      if (template == null) {
        emit(state.copyWith(eds: EdsSetupStatus.missing));
        return;
      }
    }
    emit(
      state.copyWith(
        template: template,
        eds: newLoopTemplateFits(_looper, template)
            ? EdsSetupStatus.ready
            : EdsSetupStatus.overBudget,
      ),
    );
  }

  /// Keeps the effects, tempo and pedal setup in the new session, or not.
  void keepSetup({required bool keep}) => emit(state.copyWith(keepSetup: keep));
}
