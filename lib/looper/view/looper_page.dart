import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/power_off/power_host.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/looper/view/tracks_view.dart';
import 'package:segno/session/session.dart';

/// Projects the shared session and transport owners onto the Tracks surface.
class LooperPage extends StatelessWidget {
  /// Creates the main performance surface.
  const new({super.key});

  @override
  Widget build(BuildContext context) =>
      BlocListener<SessionCubit, SessionState>(
        // Only as an Open settles: its outcome stays on the state while
        // other fields change.
        listenWhen: (before, after) =>
            before.status != after.status &&
            after.status == SessionStatus.success &&
            after.outcome == SessionOutcome.loaded,
        listener: (context, _) =>
            context.read<MonitorCubit>().projectFromRepository(),
        child: const PowerHost(child: TracksView()),
      );
}
