import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Opens [dialog] over the page, with the page's [SoundsCubit]. It goes away
/// when another board opens under it, or when [staysWhile] says no.
Future<void> showSoundsDialog(
  BuildContext context,
  Widget dialog, {
  bool Function(SoundsState state)? staysWhile,
}) {
  final sounds = context.read<SoundsCubit>();
  final spot = sounds.state.spot;
  return showCompanionDialog<void>(
    context: context,
    builder: (_) => BlocProvider.value(
      value: sounds,
      child: BlocListener<SoundsCubit, SoundsState>(
        listenWhen: (_, state) =>
            state.spot != spot || !(staysWhile?.call(state) ?? true),
        listener: (context, _) {
          final route = ModalRoute.of(context);
          // Its own button can have closed it already.
          if (route != null && route.isActive) {
            Navigator.of(context).removeRoute(route);
          }
        },
        child: dialog,
      ),
    ),
  );
}
