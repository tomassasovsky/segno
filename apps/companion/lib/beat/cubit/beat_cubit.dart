import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';

part 'beat_state.dart';

/// Plays the console's drum kits, and sets what the player keeps time by.
class BeatCubit extends Cubit<BeatState> {
  new({required this._console}) : super(const BeatState()) {
    _hear<InstrumentsInfo>(StateKeys.instruments, (instruments) {
      _instruments = instruments;
      _chooseNewKit();
    });
    _hear<TransportInfo>(StateKeys.transport, (transport) {
      _transport = transport;
    });
    _hear<ClickInfo>(StateKeys.click, (click) => _click = click);
    _show();
  }

  /// How hard a pad hits, as the console's own pads do. A screen does not say
  /// how hard it was touched.
  static const int _velocity = 100;

  final ConsoleRepository _console;
  final List<StreamSubscription<void>> _hearing = [];

  InstrumentsInfo? _instruments;
  TransportInfo? _transport;
  ClickInfo? _click;

  /// The kit that was chosen. The first one plays when it is not there.
  String? _kitId;

  /// The input of the kit that plays, and what is heard of it.
  int? _inputId;
  InputInfo? _input;
  StreamSubscription<void>? _hearingInput;

  /// The kits from before one was added, until the new one comes.
  Set<String>? _oldKits;
  bool _adding = false;

  ControlHold? _hold;

  void _hear<T extends StateValue>(String key, void Function(T? value) keep) =>
      _hearing.add(
        _console.watchValue<T>(key).listen((value) {
          keep(value);
          _show();
        }),
      );

  void _show() {
    if (isClosed) return;
    final kits = _instruments?.kits ?? const <KitInfo>[];
    final kit =
        kits.where((kit) => kit.id == _kitId).firstOrNull ?? kits.firstOrNull;
    if (kit?.input != _inputId) _hearInput(kit?.input);
    emit(
      BeatState(
        instruments: _instruments,
        kit: kit,
        input: _input,
        signature: switch (_transport) {
          TransportInfo(:final numerator, :final denominator) => (
            numerator,
            denominator,
          ),
          null => null,
        },
        signatureLocked: _transport?.signatureLocked ?? false,
        click: _click,
      ),
    );
  }

  void _hearInput(int? id) {
    _inputId = id;
    unawaited(_hearingInput?.cancel());
    // It would go on turning the level of the kit before.
    levelReleased();
    if (id == null) {
      _input = null;
      _hearingInput = null;
      return;
    }
    final key = StateKeys.input(id);
    _input = _console.value<InputInfo>(key);
    _hearingInput = _console.watchValue<InputInfo>(key).listen((input) {
      _input = input;
      _show();
    });
  }

  /// Hits the pad that plays [note].
  void hit(int note) {
    final kit = state.kit;
    if (kit == null) return;
    unawaited(
      _console.send(HitPad(kit: kit.id, note: note, velocity: _velocity)),
    );
  }

  /// Plays another kit from now on.
  void chooseKit(String id) {
    _kitId = id;
    _show();
  }

  /// Gives the kit another sound.
  void setSound(String sound) {
    final kit = state.kit;
    final old = state.sound;
    if (kit == null || old == null || old.id == sound) return;
    unawaited(
      _console.edit(
        SetKitSound(kit: kit.id, sound: sound),
        back: SetKitSound(kit: kit.id, sound: old.id),
      ),
    );
  }

  /// Adds a kit to the console's instruments, and plays it.
  void addKit() => unawaited(_addKit());

  Future<void> _addKit() async {
    if (_adding || !state.canAddKit) return;
    _adding = true;
    _oldKits = {for (final kit in state.kits) kit.id};
    final answer = await _console.send(AddKit(state.sounds.first.id));
    if (answer.status != ResultStatus.ok) _oldKits = null;
    _adding = false;
  }

  void _chooseNewKit() {
    final old = _oldKits;
    if (old == null) return;
    final added = _instruments?.kits
        .where((kit) => !old.contains(kit.id))
        .firstOrNull;
    if (added == null) return;
    _kitId = added.id;
    _oldKits = null;
  }

  /// A finger touches the level of the kit.
  void levelTouched() {
    if (state.kit case KitInfo(:final input)) {
      if (state.input case InputInfo(:final gain)) {
        _touch(SetInputLevel(input: input, gain: gain));
      }
    }
  }

  /// The finger turned the level of the kit to [gain].
  void levelTurned(double gain) {
    if (state.kit case KitInfo(:final input)) {
      _hold?.turn(SetInputLevel(input: input, gain: gain));
    }
  }

  /// The finger left the level of the kit, or that of the click.
  void levelReleased() {
    unawaited(_hold?.release());
    _hold = null;
  }

  /// A finger touches the level of the click.
  void clickLevelTouched() {
    if (state.click case ClickInfo(:final gain)) _touch(SetClickLevel(gain));
  }

  /// The finger turned the level of the click to [gain].
  void clickLevelTurned(double gain) => _hold?.turn(SetClickLevel(gain));

  void _touch(Command back) {
    levelReleased();
    _hold = _console.hold(back: back);
  }

  /// Sets the beats in a bar, and the note that a beat is.
  void setSignature((int, int) signature) {
    final old = state.signature;
    if (old == null || old == signature || state.signatureLocked) return;
    unawaited(
      _console.edit(
        SetSignature(numerator: signature.$1, denominator: signature.$2),
        back: SetSignature(numerator: old.$1, denominator: old.$2),
      ),
    );
  }

  /// Sets when the click is heard.
  void setClickMode(ClickMode mode) {
    final old = state.click?.mode;
    if (old == null || old == mode) return;
    unawaited(_console.edit(SetClickMode(mode), back: SetClickMode(old)));
  }

  /// Sets when a press on Record takes effect over a loop.
  void setTiming(RecordTiming timing) {
    final old = state.click?.timing;
    if (old == null || old == timing) return;
    unawaited(
      _console.edit(SetRecordTiming(timing), back: SetRecordTiming(old)),
    );
  }

  @override
  Future<void> close() async {
    levelReleased();
    await Future.wait([
      for (final heard in _hearing) heard.cancel(),
      ?_hearingInput?.cancel(),
    ]);
    await super.close();
  }
}
