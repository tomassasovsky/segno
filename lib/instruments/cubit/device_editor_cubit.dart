import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/device_editor_state.dart';
import 'package:segno/looper/model/owned_setting.dart';

export 'package:segno/instruments/cubit/device_editor_state.dart';

/// The device editor (SEG-109 P6): every parameter of the Live device an
/// instrument plays, drafted while a control moves and written when it is
/// let go, as the Instruments page's patch parameters are.
///
/// Drafts go to the instruments repository, which plays them at once and
/// never saves them; [InstrumentSettings.commitParams] writes them.
class DeviceEditorCubit extends Cubit<DeviceEditorState> {
  /// Edits instrument [instrumentId] through [settings].
  new({required InstrumentSettings settings, required String instrumentId})
    : this._(settings, instrumentId, switch (settings
          .repository
          .state
          .workingCopy
          .byId(instrumentId)
          ?.sound) {
        final AbletonSound sound => sound,
        _ => null,
      });

  new _(InstrumentSettings settings, String instrumentId, AbletonSound? sound)
    : _settings = settings,
      _device = sound?.device,
      super(
        _project(
          DeviceEditorState(
            instrumentId: instrumentId,
            opened: sound?.values ?? const {},
          ),
          settings.repository,
          settings.repository.state,
          sound?.device,
        ),
      ) {
    _subscription = settings.repository.states.listen(_onRuntime);
  }

  final InstrumentSettings _settings;

  /// The device the editor opened on: given another, it has nothing to edit.
  final String? _device;
  late final StreamSubscription<InstrumentsState> _subscription;

  /// The parameters whose writes are under way.
  final _committing = <String>{};

  InstrumentRepository get _instruments => _settings.repository;

  String get _id => state.instrumentId;

  /// [state] following [runtime]: the instrument while it plays a
  /// [device] sound, its parameters, and the values it plays (its draft,
  /// else saved).
  static DeviceEditorState _project(
    DeviceEditorState state,
    InstrumentRepository repository,
    InstrumentsState runtime,
    String? device,
  ) {
    final instrument = runtime.workingCopy.byId(state.instrumentId);
    final sound = instrument?.sound;
    if (sound is! AbletonSound || sound.device != device) {
      return state.copyWith(
        instrument: () => null,
        parameters: const [],
        values: const {},
        moving: () => null,
      );
    }
    final playing = runtime.deviceDrafts[state.instrumentId] ?? sound;
    return state.copyWith(
      instrument: () => instrument,
      parameters: repository.parametersOfDevice(sound.device),
      values: playing.values,
    );
  }

  void _onRuntime(InstrumentsState runtime) {
    if (!isClosed) emit(_project(state, _instruments, runtime, _device));
  }

  /// Moves parameter [name] to [value]: drafted and heard at once, not
  /// saved; the feedback line names it until it is let go.
  void move(String name, double value) => moveAll({name: value}, moving: name);

  /// Moves the parameters [values] names together, as [move] does one; the
  /// feedback line names [moving].
  void moveAll(Map<String, double> values, {required String moving}) {
    if (!_settings.setDeviceParams(_id, values).isOk) return;
    emit(state.copyWith(moving: () => moving));
  }

  /// Lets parameter [name] go at [value] (or sets a switch, a choice or a
  /// step there): drafted, then written with the rest of the sound.
  Future<void> commit(String name, double value) =>
      commitAll({name: value}, moving: name);

  /// Lets the parameters [values] names go together, as [commit] does one;
  /// the feedback line names [moving].
  Future<void> commitAll(
    Map<String, double> values, {
    required String moving,
  }) async {
    if (!_settings.setDeviceParams(_id, values).isOk) return;
    emit(state.copyWith(moving: () => moving));
    _committing.add(moving);
    final outcome = await _settings.commitParams(_id);
    _committing.remove(moving);
    if (isClosed) return;
    emit(
      state.copyWith(
        // Another control moving meanwhile keeps its feedback.
        moving: () => state.moving == moving ? null : state.moving,
        saveFailed: !outcome.isOk && outcome.status != SettingStatus.superseded,
      ),
    );
  }

  /// Drops a move not yet let go ([cancel]), because its control is about
  /// to go (another tab, or a rate mode that hides it) and would never let
  /// go. A write under way is left alone.
  void dropMove() {
    final moving = state.moving;
    if (moving != null && !_committing.contains(moving)) cancel();
  }

  /// Drops the draft of an unfinished edit (Back during an encoder edit):
  /// the saved values play again.
  void cancel() {
    _instruments.discardDraft(_id);
    emit(state.copyWith(moving: () => null));
  }

  /// Puts the sound back as it was when the editor opened, and saves it.
  Future<void> revert() async {
    final opened = state.opened;
    if (!state.edited) return;
    // Every parameter the edit changed goes back. One that was not stored
    // goes back to 0: a playable sound stores every parameter but the zero
    // amounts it leaves out (Meld's matrix, Operator's drawn waves), which
    // [DeviceEditorState.valueOf] also reads as 0.
    final values = {
      for (final name in {...state.values.keys, ...opened.keys})
        if ((opened[name] ?? 0) != (state.values[name] ?? 0))
          name: opened[name] ?? 0,
    };
    dropMove();
    await commitAll(values, moving: '');
  }

  Timer? _savedAsShown;

  /// Adds a copy of the sound as it plays now to the sound list (Save as
  /// sound), named as the sound is; [DeviceEditorState.savedAs] says how
  /// it went for two seconds.
  Future<void> saveAsSound() async {
    final sound = state.sound;
    if (sound == null) return;
    final copy = AbletonSound(
      device: sound.device,
      presetName: sound.presetName,
      values: Map.unmodifiable(state.values),
      wavetables: sound.wavetables,
      zones: sound.zones,
      effects: sound.effects,
    );
    final saved = await _settings.saveSound(
      name: sound.presetName,
      sound: copy,
    );
    if (isClosed) return;
    emit(
      state.copyWith(
        savedAs: () => saved ? SavedAsSound.saved : SavedAsSound.failed,
      ),
    );
    _savedAsShown?.cancel();
    _savedAsShown = Timer(const Duration(seconds: 2), () {
      if (!isClosed) emit(state.copyWith(savedAs: () => null));
    });
  }

  @override
  Future<void> close() async {
    _savedAsShown?.cancel();
    // A draft left behind (the editor closed mid-move) is not saved.
    if (_instruments.state.deviceDrafts.containsKey(_id)) {
      _instruments.discardDraft(_id);
    }
    await _subscription.cancel();
    await super.close();
  }
}
