import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/options_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/wifi/cubit/wifi_cubit.dart';

/// A line that says how a network is doing.
TextStyle _note(BuildContext context) =>
    TextStyle(color: context.stagePalette.muted, fontSize: 24, height: 1.4);

/// The bar of a join in flight: 6 px, white on a dark track, sweeping from
/// side to side, and still when the platform asks for no motion.
class NetworkProgressBar extends StatefulWidget {
  /// Creates a [NetworkProgressBar].
  const new({this.width = 240, super.key});

  /// The track's width.
  final double width;

  @override
  State<NetworkProgressBar> createState() => _NetworkProgressBarState();
}

class _NetworkProgressBarState extends State<NetworkProgressBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _sweep.stop();
    } else if (!_sweep.isAnimating) {
      _sweep.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: context.l10n.networkConnectingTitle,
      child: Container(
        key: const Key('network_progress'),
        width: widget.width,
        height: 6,
        decoration: BoxDecoration(
          color: context.systemPalette.track,
          borderRadius: BorderRadius.circular(3),
        ),
        child: AnimatedBuilder(
          animation: _sweep,
          builder: (context, _) => Align(
            alignment: Alignment(-1 + 2 * _sweep.value, 0),
            child: FractionallySizedBox(
              widthFactor: 0.4,
              child: Container(
                decoration: BoxDecoration(
                  color: context.stagePalette.ink,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shows the Connecting sheet over a join of [ssid] that has
/// already started on [cubit], until the join ends or Cancel ends it.
///
/// [previous] is the network that was up when the join started: the copy
/// says the console goes back to it if this fails (#1270 D13).
Future<void> showNetworkConnectingDialog(
  BuildContext context, {
  required WifiCubit cubit,
  required String ssid,
  required String? previous,
}) => showSystemSheet<void>(
  context,
  barrierDismissible: false,
  builder: (_) => BlocProvider.value(
    value: cubit,
    child: _ConnectingDialog(ssid: ssid, previous: previous),
  ),
);

class _ConnectingDialog extends StatefulWidget {
  const new({required this.ssid, required this.previous});

  final String ssid;
  final String? previous;

  @override
  State<_ConnectingDialog> createState() => _ConnectingDialogState();
}

class _ConnectingDialogState extends State<_ConnectingDialog> {
  /// The sheet's inner width.
  static const double _barWidth = 972;

  bool _closed = false;

  @override
  void initState() {
    super.initState();
    // A join that ended before this dialog was built never changes the state
    // again, so the listener below would wait forever.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.read<WifiCubit>().state.connectingSsid != widget.ssid) {
        _close();
      }
    });
  }

  void _close() {
    if (_closed || !mounted) return;
    _closed = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final previous = widget.previous;
    return BlocListener<WifiCubit, WifiState>(
      listenWhen: (before, now) => now.connectingSsid != widget.ssid,
      listener: (_, _) => _close(),
      child: SystemSheet(
        key: const Key('network_connecting_dialog'),
        title: l10n.networkConnectingTo(widget.ssid),
        actions: [
          SystemButton(
            key: const Key('network_connecting_cancel'),
            label: l10n.cancel,
            onPressed: () {
              unawaited(context.read<WifiCubit>().cancelConnect());
              _close();
            },
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 28,
          children: [
            const NetworkProgressBar(width: _barWidth),
            // Two lines, held, so the sheet keeps its size when the note
            // changes.
            SizedBox(
              height: 2 * 24 * 1.4,
              child: BlocBuilder<WifiCubit, WifiState>(
                buildWhen: (before, now) => before.retrying != now.retrying,
                builder: (context, state) => AppText(
                  state.retrying
                      ? l10n.networkRetrying
                      : previous != null && previous != widget.ssid
                      ? l10n.networkConnectingFallback(previous)
                      : l10n.networkConnectingChecking,
                  key: const Key('network_connecting_note'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: _note(context),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the musician chose on the Network details dialog.
enum NetworkDetailsAction {
  /// Join the network with the key the console holds (or none, if open).
  connect,

  /// Drop the current connection.
  disconnect,

  /// Give the saved network a new key.
  changePassword,

  /// Remove the saved network, once confirmed.
  forget,
}

/// Shows the Network details sheet for [ssid]: its status, and for a saved
/// network Connect automatically, Change password and Forget, then Close
/// and Connect or Disconnect. Connect automatically applies in place; the
/// other choices close the sheet and come back as its result.
Future<NetworkDetailsAction?> showNetworkDetailsDialog(
  BuildContext context, {
  required WifiCubit cubit,
  required String ssid,
}) => showSystemSheet<NetworkDetailsAction>(
  context,
  builder: (_) => BlocProvider.value(
    value: cubit,
    child: _DetailsDialog(ssid: ssid),
  ),
);

class _DetailsDialog extends StatelessWidget {
  const new({required this.ssid});

  final String ssid;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<WifiCubit>().state;
    final status = state.status;
    final connected = status.connected && status.ssid == ssid;
    final autoConnect = status.autoConnect[ssid];
    final saved = autoConnect != null;
    final network = state.networks.where((n) => n.ssid == ssid).firstOrNull;
    final secured = network?.secured ?? saved;
    void choose(NetworkDetailsAction action) =>
        Navigator.of(context).pop(action);

    final line = connected
        ? (state.noInternet
              ? l10n.networkConnectedNoInternet
              : l10n.networkConnected)
        : saved
        ? l10n.networkSavedNetwork
        : secured
        ? l10n.networkPasswordRequired
        : l10n.networkOpenNetwork;
    return SystemSheet(
      key: const Key('network_details_dialog'),
      title: ssid,
      actions: [
        SystemButton(
          key: const Key('network_details_close'),
          label: l10n.close,
          onPressed: () => Navigator.of(context).pop(),
        ),
        const Spacer(),
        if (connected)
          SystemButton(
            key: const Key('network_disconnect'),
            label: l10n.networkDisconnect,
            onPressed: state.busy
                ? null
                : () => choose(NetworkDetailsAction.disconnect),
          )
        else
          SystemButton(
            key: const Key('network_connect'),
            label: l10n.networkConnect,
            primary: true,
            // A saved network out of range has nothing to join.
            onPressed: state.busy || !(network?.inRange ?? false)
                ? null
                : () => choose(NetworkDetailsAction.connect),
          ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 26,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              AppText(
                line,
                key: const Key('network_details_status'),
                style: _note(context),
              ),
              if (connected && status.ip.isNotEmpty)
                NetworkIpChip(ip: status.ip),
            ],
          ),
          if (saved) ...[
            const SizedBox(height: 16),
            _SwitchRow(
              label: l10n.networkAutoConnect,
              toggle: BoardToggle(
                key: const Key('network_auto_connect'),
                on: autoConnect,
                semanticLabel: l10n.networkAutoConnect,
                onTap: state.busy
                    ? null
                    : () => unawaited(
                        context.read<WifiCubit>().setAutoConnect(
                          ssid,
                          enabled: !autoConnect,
                        ),
                      ),
              ),
            ),
            if (secured)
              SheetOptionRow(
                key: const Key('network_change_password'),
                label: l10n.networkChangePassword,
                onTap: state.busy
                    ? null
                    : () => choose(NetworkDetailsAction.changePassword),
              ),
            SheetOptionRow(
              key: const Key('network_forget'),
              label: l10n.wifiForgetConfirmAction,
              destructive: true,
              last: true,
              onTap: state.busy
                  ? null
                  : () => choose(NetworkDetailsAction.forget),
            ),
          ],
        ],
      ),
    );
  }
}

/// The details sheet's row with a switch, set as its [SheetOptionRow]s.
class _SwitchRow extends StatelessWidget {
  const new({required this.label, required this.toggle});

  final String label;
  final BoardToggle toggle;

  @override
  Widget build(BuildContext context) => Container(
    height: SheetOptionRow.height,
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(color: context.stagePalette.divider, width: 2),
      ),
    ),
    child: Row(
      spacing: 18,
      children: [
        Expanded(
          child: AppText(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SheetOptionRow.labelStyle(context),
          ),
        ),
        toggle,
      ],
    ),
  );
}

/// Asks before forgetting the saved network [ssid]: its password is deleted
/// from the console. True when confirmed.
Future<bool> showNetworkForgetDialog(
  BuildContext context, {
  required String ssid,
}) {
  final l10n = context.l10n;
  return showConfirmSheet(
    context,
    sheetKey: const Key('network_forget_dialog'),
    title: l10n.wifiForgetTitleNamed(ssid),
    body: l10n.wifiForgetBody,
    confirmLabel: l10n.wifiForgetConfirmAction,
    destructive: true,
  );
}

/// The connection's address beside its status line: "IP 192.168.1.42".
class NetworkIpChip extends StatelessWidget {
  /// Creates a [NetworkIpChip].
  const new({required this.ip, super.key});

  /// The IPv4 address.
  final String ip;

  @override
  Widget build(BuildContext context) => AppText(
    context.l10n.networkIp(ip),
    key: const Key('network_ip'),
    style: _note(context)
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
  );
}
