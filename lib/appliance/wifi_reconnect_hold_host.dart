import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/appliance/cubit/wifi_reconnect_hold_cubit.dart';
import 'package:segno/appliance/idle_dim_host.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/performance/performance.dart';
import 'package:wifi_repository/wifi_repository.dart';

/// Holds the appliance's background WiFi reconnect while the music plays or
/// records, by the measure that keeps the panels awake ([musicKeepsAwake]).
///
/// Released, the reconnect catches up (#1337).
class WifiReconnectHoldHost extends StatelessWidget {
  /// Creates a [WifiReconnectHoldHost] around [child].
  const new({required this.child, super.key});

  /// The app.
  final Widget child;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) =>
        WifiReconnectHoldCubit(wifi: context.read<WifiRepository>()),
    child: _WifiReconnectHoldSync(child: child),
  );
}

class _WifiReconnectHoldSync extends StatefulWidget {
  const new({required this.child});

  final Widget child;

  @override
  State<_WifiReconnectHoldSync> createState() => _WifiReconnectHoldSyncState();
}

class _WifiReconnectHoldSyncState extends State<_WifiReconnectHoldSync> {
  @override
  void initState() {
    super.initState();
    _sync();
  }

  void _sync() => context.read<WifiReconnectHoldCubit>().sync(
    hold: musicKeepsAwake(context),
  );

  @override
  Widget build(BuildContext context) => MultiBlocListener(
    listeners: [
      BlocListener<LooperBloc, LooperState>(listener: (_, _) => _sync()),
      BlocListener<PerformanceRecorderCubit, PerformanceRecorderState>(
        listener: (_, _) => _sync(),
      ),
      BlocListener<BackingCubit, BackingCubitState>(
        listenWhen: (previous, current) =>
            previous.backing.player.transport !=
            current.backing.player.transport,
        listener: (_, _) => _sync(),
      ),
    ],
    child: widget.child,
  );
}
