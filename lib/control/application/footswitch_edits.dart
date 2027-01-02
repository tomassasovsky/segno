import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/control/cubit/control_cubit.dart';

/// What became of a change to what the footswitches turn.
enum FootswitchResult {
  /// It is as it was asked for.
  done,

  /// What the footswitches could turn on would not fit together.
  overBudget,

  /// It could not be saved.
  notSaved,
}

/// What a [FootswitchEdits.move] did, and how to take it back. Nothing is to
/// be taken back when nothing changed.
typedef FootswitchMove = ({
  FootswitchResult result,
  Future<FootswitchResult> Function()? back,
});

/// Reads what the footswitches turn.
extension ControlFootswitches on ControlState {
  /// What every footswitch turns on and off.
  FxFootswitches get footswitches =>
      FxFootswitches(globalBindings, pedalSetup.external);
}

/// Chooses which footswitch turns an effect, or a whole chain of them. What the
/// console's own turn and what those on the CTRL jacks turn are saved apart.
class FootswitchEdits {
  /// Creates [FootswitchEdits] that save through [_control].
  const new(this._control);

  final ControlCubit _control;

  /// What every footswitch turns now.
  FxFootswitches get now => _control.state.footswitches;

  /// Has [to] alone turn [target] on and off, or no footswitch.
  Future<FootswitchMove> move(FxBindingTarget target, FxFootswitch? to) async {
    final before = now;
    if (before.moved(target, to) == before) {
      return (result: FootswitchResult.done, back: null);
    }
    final result = await _write(
      (now) => now.moved(target, to),
      jacksFirst: to is JackFootswitch,
    );
    return (
      result: result,
      back: result == FootswitchResult.done
          ? () => _write(
              (now) => now.movedBack(before, target, to),
              jacksFirst: before.of(target).any((on) => on is JackFootswitch),
            )
          : null,
    );
  }

  /// Has every footswitch that turns [from] turn [to] instead, or none.
  Future<FootswitchResult> repoint(
    FxBindingTarget from,
    FxBindingTarget to,
  ) async {
    if (now.of(from).isEmpty) return FootswitchResult.done;
    final result = await _write(
      (now) => now.repointed(from, to),
      jacksFirst: false,
    );
    // The console's own may be saved and those on the jacks not.
    if (result != FootswitchResult.done) {
      await _write((now) => now.repointed(to, from), jacksFirst: false);
    }
    return result;
  }

  Future<FootswitchResult> _write(
    FxFootswitches Function(FxFootswitches now) change, {
    required bool jacksFirst,
  }) async {
    Future<void> console() => _control.changeGlobalBindings(
      (current) => change(FxFootswitches(current, now.external)).bindings,
    );
    Future<void> jacks() async {
      final now = this.now;
      if (change(now).external == now.external) return;
      await _control.changePedalSetup(
        (current) => current.copyWith(
          external: change(FxFootswitches(now.bindings, current.external))
              .external,
        ),
      );
    }

    try {
      // Where it goes first: refused there, it stays where it was.
      for (final save in jacksFirst ? [jacks, console] : [console, jacks]) {
        await save();
      }
      return FootswitchResult.done;
    } on FxReachOverBudget {
      return FootswitchResult.overBudget;
    } on Object {
      return FootswitchResult.notSaved;
    }
  }
}
