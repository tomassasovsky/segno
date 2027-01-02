import 'dart:async';

import 'package:companion_repository/companion_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/svg_path.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/wifi/cubit/wifi_cubit.dart';
import 'package:segno/wifi/view/network_dialogs.dart';
import 'package:segno/wifi/view/network_password_sheet.dart';
import 'package:segno/wifi/wifi_error_message.dart';
import 'package:segno/wifi/wifi_network_visibility.dart';
import 'package:wifi_repository/wifi_repository.dart';

/// Setup > Network, the SetupNetwork board: the Wi-Fi block (the switch, the
/// network the console is on and Manage), This console (its name and
/// the phones and tablets that control it), the wired connection while a
/// cable is in, and Other networks under them with Scan.
///
/// Owns its [WifiCubit] for as long as it is open, so the radio is followed
/// and scanned, and the internet checked, only while the page is on screen
/// (#1817).
class NetworkSettingsPage extends StatelessWidget {
  /// Creates a [NetworkSettingsPage] over the provided [WifiRepository].
  const new({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) =>
        WifiCubit(log: AppLog.sink, repository: context.read<WifiRepository>()),
    child: const _NetworkView(),
  );
}

class _NetworkView extends StatefulWidget {
  const new();

  @override
  State<_NetworkView> createState() => _NetworkViewState();
}

class _NetworkViewState extends State<_NetworkView> {
  WifiCubit get _cubit => context.read<WifiCubit>();

  /// The network whose new password failed to join for a reason other than
  /// the key, so Try again stays a password change: a refusal on the retry
  /// reopens the change sheet, not the join sheet.
  String? _failedChange;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_cubit.start());
    });
  }

  /// Switches the radio; switched on, it looks for networks at once.
  Future<void> _setEnabled(bool enabled) async {
    final cubit = _cubit;
    await cubit.setEnabled(enabled: enabled);
    if (enabled && cubit.state.status.enabled) await cubit.scan();
  }

  /// Asks for [ssid]'s password and joins with it. [change] gives a saved
  /// network a new key instead; [error] says why the sheet is back.
  Future<void> _askPassword(
    String ssid, {
    bool change = false,
    String? error,
  }) async {
    final psk = await showNetworkPasswordSheet(
      context,
      ssid: ssid,
      error: error,
    );
    if (psk == null || !mounted) return;
    await _connect(ssid, psk: psk, change: change);
  }

  /// Joins [ssid], showing the Connecting dialog while it runs. A key the
  /// network refused goes back to the sheet that typed it (pen 29/04).
  Future<void> _connect(String ssid, {String? psk, bool change = false}) =>
      _follow(
        ssid,
        change && psk != null
            ? (cubit) => cubit.changePassword(ssid, psk)
            : (cubit) => cubit.connect(ssid, psk: psk),
        change: change,
      );

  /// The Wi-Fi block's Try again: the failed join of [ssid] again, with its
  /// key.
  Future<void> _retry(String ssid) =>
      _follow(ssid, (cubit) => cubit.retry(), change: _failedChange == ssid);

  /// Starts the join of [ssid] that [start] makes and follows it to its end.
  Future<void> _follow(
    String ssid,
    Future<void> Function(WifiCubit cubit) start, {
    bool change = false,
  }) async {
    final cubit = _cubit;
    final status = cubit.state.status;
    final previous = status.connected ? status.ssid : null;
    final join = start(cubit);
    if (cubit.state.connectingSsid == ssid) {
      await showNetworkConnectingDialog(
        context,
        cubit: cubit,
        ssid: ssid,
        previous: previous,
      );
    }
    await join;
    if (!mounted) return;
    final state = cubit.state;
    _failedChange = change && state.failedSsid == ssid ? ssid : null;
    if (state.failedSsid == ssid &&
        state.joinError == WifiJoinError.wrongPassword) {
      await _askPassword(
        ssid,
        change: change,
        error: context.l10n.wifiConnectFailedPassword,
      );
    }
  }

  Future<void> _details(String ssid) async {
    final cubit = _cubit;
    final action = await showNetworkDetailsDialog(
      context,
      cubit: cubit,
      ssid: ssid,
    );
    if (!mounted) return;
    switch (action) {
      case null:
        return;
      case NetworkDetailsAction.connect:
        await _connect(ssid);
      case NetworkDetailsAction.disconnect:
        await cubit.disconnect();
      case NetworkDetailsAction.changePassword:
        await _askPassword(ssid, change: true);
      case NetworkDetailsAction.forget:
        if (await showNetworkForgetDialog(context, ssid: ssid)) {
          await cubit.forget(ssid);
        }
    }
  }

  void _open(WifiNetwork network) {
    // A secured network the console holds no key for has one thing to do:
    // take a password. Everything else opens its details.
    if (network.secured && !network.saved) {
      unawaited(_askPassword(network.ssid));
    } else {
      unawaited(_details(network.ssid));
    }
  }

  /// Names the console, as About's Rename does.
  Future<void> _rename(String current) async {
    final l10n = context.l10n;
    final facts = context.read<ConsoleFactsCubit>();
    final name = await showConsoleRenameSheet(
      context,
      title: l10n.aboutRenameTitle,
      subtitle: l10n.aboutNameRow,
      current: current,
      fieldLabel: l10n.aboutNameRow,
      // An empty name hands the console back the name it shipped with.
      allowEmpty: true,
    );
    if (name == null) return;
    await facts.rename(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<WifiCubit>().state;
    final facts = context.watch<ConsoleFactsCubit>().state;
    // A name hangs off the serial, so a build that read none has no name of
    // its own to show or change.
    final hasName = facts.facts.serial.isNotEmpty;
    final hasCompanion = context.read<CompanionRepository?>() != null;
    final on = state.status.enabled;
    final wired = state.status.wired;
    final idle = !state.busy && state.connectingSsid == null;

    return MultiBlocListener(
      listeners: [
        // A new connection is checked at once, and so is the one a join or a
        // disconnect leaves up, even on the same network (#1860); the timer
        // keeps it fresh.
        BlocListener<WifiCubit, WifiState>(
          listenWhen: (before, now) =>
              now.status.connected &&
              now.connectingSsid == null &&
              !now.disconnecting &&
              (!before.status.connected ||
                  before.status.ssid != now.status.ssid ||
                  before.connectingSsid != null ||
                  before.disconnecting),
          listener: (_, _) => unawaited(_cubit.checkConnectivity()),
        ),
        // So is a wired link that came up.
        BlocListener<WifiCubit, WifiState>(
          listenWhen: (before, now) => before.status.wired != now.status.wired,
          listener: (_, _) => unawaited(_cubit.checkWiredConnectivity()),
        ),
      ],
      child: SetupFrame(
        title: l10n.settingsNetworkTitle,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 13,
                    child: _WifiBlock(
                      state: state,
                      onEnabled: state.busy
                          ? null
                          : (value) => unawaited(_setEnabled(value)),
                      onManage: (ssid) => unawaited(_details(ssid)),
                      onReconnect: (ssid) => unawaited(_connect(ssid)),
                      onRetry: (ssid) => unawaited(_retry(ssid)),
                    ),
                  ),
                  if (hasName || hasCompanion || wired != null) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 10,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (hasName || hasCompanion)
                            Expanded(
                              child: SetupBlock(
                                key: const Key('network_console'),
                                title: l10n.setupThisConsole,
                                gap: 0,
                                children: [
                                  if (hasName)
                                    SetupLinkRow(
                                      key: const Key('network_console_name'),
                                      label: l10n.aboutNameRow,
                                      value: facts.consoleName.isEmpty
                                          ? l10n.aboutDefaultName
                                          : facts.consoleName,
                                      last: !hasCompanion,
                                      onTap: () =>
                                          unawaited(_rename(facts.consoleName)),
                                    ),
                                  if (hasCompanion)
                                    SetupLinkRow(
                                      key: const Key('network_companion'),
                                      label: l10n.companionTitle,
                                      last: true,
                                      onTap: () =>
                                          unawaited(openCompanionSettings()),
                                    ),
                                ],
                              ),
                            ),
                          if ((hasName || hasCompanion) && wired != null)
                            const SizedBox(height: 12),
                          if (wired != null)
                            _WiredBlock(
                              wired: wired,
                              noInternet: state.wiredNoInternet,
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (state.supported) ...[
              const SizedBox(height: 12),
              Expanded(
                child: SetupBlock(
                  key: const Key('network_others'),
                  title: l10n.networkNetworksHeading,
                  headRight: SetupMorphButton(
                    key: const Key('network_scan'),
                    anchor: SetupMorphAnchor.end,
                    label: state.scanning
                        ? l10n.networkScanning
                        : l10n.networkScan,
                    onTap: on && idle && !state.scanning
                        ? () => unawaited(_cubit.scan())
                        : null,
                  ),
                  children: [
                    Expanded(
                      child: _NetworkList(
                        state: state,
                        onOpen: idle ? _open : null,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The Wi-Fi block: the switch at its head, then the network the console is
/// on (or why it is on none) with the one thing to do about it (Manage,
/// Reconnect), and a failed join's reason with Try again under it.
class _WifiBlock extends StatelessWidget {
  const new({
    required this.state,
    required this.onEnabled,
    required this.onManage,
    required this.onReconnect,
    required this.onRetry,
  });

  final WifiState state;
  final ValueChanged<bool>? onEnabled;
  final ValueChanged<String> onManage;
  final ValueChanged<String> onReconnect;
  final ValueChanged<String> onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final status = state.status;
    // The page's own join, or one NetworkManager started by itself (a
    // saved network coming back, segno-wifi-retry), followed live.
    final joining =
        state.connectingSsid ??
        (status.connecting && status.ssid.isNotEmpty ? status.ssid : null);
    final lost = state.lostSsid;
    final connected = status.connected && status.ssid.isNotEmpty;
    final idle = !state.busy && state.connectingSsid == null;

    final (String title, String detail) = !state.settled
        // Nothing is known about the radio before the first read answers.
        ? state.errorMessage == null
              ? (l10n.setupChecking, '')
              : (l10n.networkUnavailableTitle, l10n.networkActionFailed)
        : !state.supported
        ? (l10n.networkUnavailableTitle, l10n.wifiUnsupportedBody)
        : !status.enabled
        ? (l10n.networkOffTitle, l10n.networkOffDetail)
        : joining != null
        ? (l10n.networkConnectingTitle, joining)
        : connected
        ? (
            status.ssid,
            _connectedText(l10n, ip: status.ip, noInternet: state.noInternet),
          )
        : lost != null
        ? (l10n.networkLostTitle, lost)
        : (l10n.networkIdleTitle, l10n.networkIdleDetail);

    // A join's own failure is told here; the unavailable line already says
    // what went wrong.
    final failedSsid = state.failedSsid;
    final reason = state.joinError;
    final error = !state.supported || joining != null
        ? null
        : reason != null && failedSsid != null
        ? wifiJoinErrorMessage(l10n, reason, failedSsid)
        : state.errorMessage != null
        ? l10n.networkActionFailed
        : null;
    // A wrong key goes back to the password sheet; every other failed join
    // can be tried again from here, with the key it was given.
    final retry =
        error != null &&
            failedSsid != null &&
            reason != null &&
            reason != WifiJoinError.wrongPassword
        ? failedSsid
        : null;

    // Manage and Reconnect are one button that turns into the other.
    final action = !state.supported || !status.enabled
        ? null
        : joining != null
        ? const NetworkProgressBar(width: 160)
        : connected
        ? SetupMorphButton(
            key: const Key('network_card_action'),
            anchor: SetupMorphAnchor.end,
            label: l10n.networkManage,
            onTap: idle ? () => onManage(status.ssid) : null,
          )
        : lost != null
        ? SetupMorphButton(
            key: const Key('network_card_action'),
            anchor: SetupMorphAnchor.end,
            label: l10n.networkReconnect,
            onTap: idle ? () => onReconnect(lost) : null,
          )
        : null;

    return SetupBlock(
      key: const Key('network_connection_card'),
      title: l10n.networkWifiLabel,
      headRight: state.supported
          ? SetupSwitch(
              key: const Key('network_wifi_switch'),
              semanticLabel: l10n.networkWifiLabel,
              on: status.enabled,
              autofocus: true,
              onChanged: onEnabled,
            )
          : null,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              WifiBars(
                bars: connected && joining == null
                    ? wifiSignalBars(status.signal)
                    : 0,
              ),
              const SizedBox(width: 20),
              Expanded(
                child: MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        key: const Key('network_card_title'),
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w700,
                          color: context.setupPalette.ink,
                          height: 1.2,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        detail,
                        key: const Key('network_card_detail'),
                        style: TextStyle(
                          fontSize: 20,
                          color: context.setupPalette.muted,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 20),
              // Holds the button's height whatever the slot shows, so the
              // block does not jump when a join starts or ends.
              SizedBox(
                height: 64,
                child: AnimatedSwitcher(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : SetupMorphButton.duration,
                  switchInCurve: Curves.easeOut,
                  switchOutCurve: Curves.easeOut,
                  layoutBuilder: (current, previous) => Stack(
                    alignment: Alignment.centerRight,
                    children: [...previous, ?current],
                  ),
                  child: action ?? const SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
        if (error != null)
          Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    error,
                    key: const Key('network_card_error'),
                    style: TextStyle(
                      fontSize: 20,
                      color: context.setupPalette.amber,
                      height: 1.3,
                    ),
                  ),
                ),
              ),
              if (retry != null) ...[
                const SizedBox(width: 20),
                SetupButton(
                  key: const Key('network_retry'),
                  label: l10n.networkTryAgain,
                  onTap: idle ? () => onRetry(retry) : null,
                ),
              ],
            ],
          ),
      ],
    );
  }
}

/// The wired connection, there while a cable is in the Ethernet port: whether
/// it is up, its address and its own internet check. Nothing to press: it
/// takes its address by itself.
class _WiredBlock extends StatelessWidget {
  const new({required this.wired, required this.noInternet});

  final WiredStatus wired;
  final bool noInternet;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupBlock(
      key: const Key('network_wired'),
      title: l10n.networkWiredLabel,
      help: wired.connecting
          ? l10n.networkConnectingTitle
          : wired.connected
          ? _connectedText(l10n, ip: wired.ip, noInternet: noInternet)
          : l10n.setupNotConnected,
    );
  }
}

/// How a connection that is up reads, on Wi-Fi or by cable: its address, and
/// whether it has no internet.
String _connectedText(
  AppLocalizations l10n, {
  required String ip,
  required bool noInternet,
}) => switch ((noInternet, ip.isEmpty)) {
  (false, true) => l10n.networkConnected,
  (true, true) => l10n.networkConnectedNoInternet,
  (false, false) => l10n.networkConnectedAt(ip),
  (true, false) => l10n.networkConnectedNoInternetAt(ip),
};

/// Every network but the one the console is on, in [visibleWifiNetworks]'
/// order.
class _NetworkList extends StatelessWidget {
  const new({required this.state, required this.onOpen});

  final WifiState state;
  final ValueChanged<WifiNetwork>? onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final networks = visibleWifiNetworks(state);
    if (!state.status.enabled || networks.isEmpty) {
      final message = !state.status.enabled
          ? l10n.networkListOff
          : state.scanning
          ? l10n.networkScanning
          : state.networks.isEmpty
          ? l10n.networkListEmpty
          : l10n.networkListNoOthers;
      return Align(
        alignment: Alignment.topLeft,
        child: Text(
          message,
          key: const Key('network_list_empty'),
          style: SetupText.rowValue(context),
        ),
      );
    }
    return ListView.builder(
      key: const Key('network_list'),
      padding: EdgeInsets.zero,
      itemCount: networks.length,
      itemBuilder: (context, index) {
        final network = networks[index];
        final open = onOpen;
        return _NetworkRow(
          network: network,
          last: index == networks.length - 1,
          onTap: open == null ? null : () => open(network),
        );
      },
    );
  }
}

/// One network: its bars, its name (and Saved under it), a lock when it
/// takes a password, and the chevron.
class _NetworkRow extends StatelessWidget {
  const new({required this.network, required this.last, required this.onTap});

  final WifiNetwork network;
  final bool last;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final note = !network.saved
        ? null
        : network.inRange
        ? l10n.networkSaved
        : l10n.networkSavedNotInRange;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: [
        network.ssid,
        ?note,
        if (network.secured && !network.saved) l10n.networkSecured,
      ].join(', '),
      excludeSemantics: true,
      child: SetupFocusable(
        key: Key('network_row_${network.ssid}'),
        ringGap: SetupFocusable.rowGap,
        onActivate: onTap,
        child: Container(
          // 84 inside the 2 px rule, as the board's rows are.
          constraints: const BoxConstraints(minHeight: 86),
          decoration: last
              ? null
              : BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: context.setupPalette.rule,
                      width: 2,
                    ),
                  ),
                ),
          child: Row(
            children: [
              WifiBars(
                bars: network.inRange ? wifiSignalBars(network.signal) : 0,
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      network.ssid,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SetupText.rowLabel(context).copyWith(fontSize: 24),
                    ),
                    if (note != null) ...[
                      const SizedBox(height: 3),
                      Text(note, style: SetupText.rowSub(context)),
                    ],
                  ],
                ),
              ),
              if (network.secured) ...[
                const SizedBox(width: 18),
                SetupGlyphIcon(
                  SetupGlyph.lock,
                  size: 24,
                  stroke: 2.2,
                  color: context.setupPalette.dim,
                ),
              ],
              const SizedBox(width: 18),
              SetupGlyphIcon(
                SetupGlyph.chevron,
                size: 26,
                stroke: 2.6,
                color: context.setupPalette.dim,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The board's Wi-Fi mark, 40 square: three arcs and a dot, the first
/// [bars] arcs (from the dot out) in ink and the rest in the track grey.
/// With no bars the whole mark is grey.
class WifiBars extends StatelessWidget {
  /// Creates a [WifiBars].
  const new({required this.bars, super.key});

  /// How many arcs are lit, 0 to 3.
  final int bars;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(40),
    painter: _WifiBarsPainter(bars: bars, setupPalette: context.setupPalette),
  );
}

class _WifiBarsPainter extends CustomPainter {
  const new({required this.bars, required this.setupPalette});

  final SetupPalette setupPalette;

  final int bars;

  /// The arcs from the dot out, in the board's 24-unit box.
  static const _arcs = [
    'M8 15.5a5.5 5.5 0 0 1 8 0',
    'M5 12.5a10 10 0 0 1 14 0',
    'M2 9.3a14.5 14.5 0 0 1 20 0',
  ];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (final (i, d) in _arcs.indexed) {
      stroke.color = i < bars ? setupPalette.ink : setupPalette.trackFill;
      canvas.drawPath(svgPath(d), stroke);
    }
    canvas.drawCircle(
      const Offset(12, 19),
      1.6,
      Paint()..color = bars > 0 ? setupPalette.ink : setupPalette.trackFill,
    );
  }

  @override
  bool shouldRepaint(_WifiBarsPainter oldDelegate) =>
      oldDelegate.bars != bars || oldDelegate.setupPalette != setupPalette;
}
