import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart' show InputMonitor;
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/model/instrument_feedback.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';

/// Every reason [instrument] may be silent now, in the page's order (D6),
/// watched from [context] so the caller rebuilds when one changes: the
/// Instruments page's feedback line and the device editor's say the same.
List<SilentReason> watchSilentReasons(
  BuildContext context,
  Instrument instrument,
) {
  final runtime = context.select<InstrumentsCubit, InstrumentsState>(
    (cubit) => cubit.state.runtime,
  );
  final monitor = context.select<MonitorCubit, InputMonitor>(
    (cubit) => cubit.state.forInput(instrument.source),
  );
  final autoOpen = context.select<LooperBloc, bool>(
    (bloc) => bloc.state.autoMonitorArms(instrument.source),
  );
  return silentReasons(
    instrument: instrument,
    runtime: runtime,
    monitor: monitor,
    autoOpen: autoOpen,
    computerKeys: !context.read<ApplianceHost>().isConsole,
  );
}

/// [reasons] in words, joined by " · ", a disconnected device by its name.
String silentReasonsLine(
  BuildContext context,
  Instrument instrument,
  List<SilentReason> reasons,
) {
  final l10n = context.l10n;
  final deviceNames = context.select<InstrumentsCubit, Map<String, String>>(
    (cubit) => cubit.state.deviceNames,
  );
  final device = instrument.midi.deviceId;
  return reasons
      .map(
        (r) => silentReasonText(
          l10n,
          r,
          device: deviceNames[device] ?? device ?? l10n.instrumentsMidiInput,
        ),
      )
      .join(' · ');
}
