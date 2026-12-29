import 'dart:async';

import 'package:bloc/bloc.dart';
import 'package:console_facts_repository/console_facts_repository.dart';

/// Whether the power supply is too weak for the console (SEG-102).
class LowPowerCubit({required ConsoleFactsRepository facts})
    extends Cubit<bool> {
  /// Creates a [LowPowerCubit] following [facts].
  this : super(false) {
    _sub = facts.lowPower().listen(emit);
  }

  late final StreamSubscription<bool> _sub;

  @override
  Future<void> close() async {
    await _sub.cancel();
    return await super.close();
  }
}
