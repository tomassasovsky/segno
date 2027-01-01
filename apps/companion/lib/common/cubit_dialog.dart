import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Opens [dialog] over the page, with the page's cubit [C]. It goes away when
/// [staysWhile] says no, such as when what it is about is gone.
Future<void> showCubitDialog<C extends StateStreamableSource<S>, S>(
  BuildContext context,
  Widget dialog, {
  required bool Function(S state) staysWhile,
}) {
  final cubit = context.read<C>();
  return showCompanionDialog<void>(
    context: context,
    builder: (_) => BlocProvider.value(
      value: cubit,
      child: BlocListener<C, S>(
        listenWhen: (_, state) => !staysWhile(state),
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
