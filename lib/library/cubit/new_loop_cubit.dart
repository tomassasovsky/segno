import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/library/application/eds_setup.dart';
import 'package:segno/looper/model/sound_rig.dart';
import 'package:segno/session/new_loop_template.dart';

part 'new_loop_state.dart';

/// The New session sheet's choice of what the new session starts with
/// (#1513 D1), and, for Ed's setup, its sounds read and checked against the
/// effects budget before Start new session is offered (D3).
class NewLoopCubit({
  required final FxCatalogueRepository _catalogue,
  required final LooperRepository _looper,
  required final Map<int, String> _inputNames,
}) extends Cubit<NewLoopState> {
  /// Creates the sheet's state, with Empty tracks chosen. Ed's setup's
  /// sounds are read from [_catalogue], and a template is checked against
  /// the effects budget on [_looper]'s live chains. [_inputNames] is what the
  /// player calls the inputs, which says where the guitar and the mic are.
  this : super(const NewLoopState());

  /// Chooses [start]. Ed's setup reads its sounds the first time, and is
  /// checked against the budget each time it is chosen. Empty tracks never
  /// waits for them.
  Future<void> choose(NewLoopStart start) async {
    if (start != NewLoopStart.edsSetup) {
      emit(state.copyWith(start: start));
      return;
    }
    // The inputs are read once, so a choice made here stays. A stereo pair
    // whose other side the interface lacks cannot be recorded.
    final inputs = state.edsInputs == null
        ? [
            for (final source in SoundRig.of(_looper.state).inputs)
              if (sidesOf(source).every(_looper.isSource)) source,
          ]
        : state.inputs;
    emit(
      state.copyWith(
        start: start,
        inputs: inputs,
        edsInputs: state.edsInputs ?? guessEdsInputs(inputs, _inputNames),
      ),
    );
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

  /// Has [part] of Ed's setup record [source].
  void chooseInput(EdsInput part, SoundSource source) {
    final chosen = state.edsInputs;
    if (chosen == null) return;
    emit(
      state.copyWith(
        edsInputs: switch (part) {
          EdsInput.guitar => (guitar: source, mic: chosen.mic),
          EdsInput.mic => (guitar: chosen.guitar, mic: source),
        },
      ),
    );
  }

  /// Keeps the effects, tempo and pedal setup in the new session, or not.
  void keepSetup({required bool keep}) => emit(state.copyWith(keepSetup: keep));
}
