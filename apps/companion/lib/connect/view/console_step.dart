import 'dart:async';

import 'package:companion/app/app_version.dart';
import 'package:companion/connect/cubit/connect_cubit.dart';
import 'package:companion/connect/view/connect_field.dart';
import 'package:companion/connect/view/connect_step.dart';
import 'package:companion/connect/view/connect_trouble_text.dart';
import 'package:companion/connect/view/link_notice.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The way to a console: by its code, or from a list. Says how the link is when
/// there is one.
class const ConsoleStep({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConnectCubit>().state;
    final connect = context.read<ConnectCubit>();
    final scale = context.scale;
    return ConnectColumn(
      padding: EdgeInsets.all(scale(context.isWide ? 24 : 12)),
      children: [
        Semantics(
          header: true,
          namesRoute: true,
          child: Text(
            _titleOf(l10n, state),
            textAlign: TextAlign.center,
            style: context.type.page.copyWith(fontSize: scale(32)),
          ),
        ),
        if (state.console.link != ConsoleLinkStatus.none) _Link(state: state),
        _ScanButton(onTap: state.isBusy ? null : connect.scan),
        _Consoles(state: state),
        _TypedAddress(isBusy: state.isBusy, trouble: state.trouble),
        Wrap(
          alignment: WrapAlignment.center,
          children: [
            if (!state.isPretend)
              CompanionButton(
                label: l10n.connectTry,
                onPressed: () => unawaited(connect.tryPretend()),
              ),
            CompanionButton(
              label: l10n.connectLicences,
              onPressed: () => showLicensePage(
                context: context,
                applicationVersion: kAppVersion,
              ),
            ),
            CompanionButton(
              label: l10n.connectNotNow,
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      ],
    );
  }

  static String _titleOf(AppLocalizations l10n, ConnectState state) =>
      switch (state.console.link) {
        ConsoleLinkStatus.connecting => switch (state.chosen) {
          final console? => l10n.connectConnectingTo(console.name),
          null => l10n.connectConnecting,
        },
        ConsoleLinkStatus.quiet => l10n.connectQuiet,
        ConsoleLinkStatus.online =>
          state.isPretend ? l10n.connectNotReal : l10n.segnoOn,
        _ => LinkNotice.of(l10n, state.console).title,
      };
}

/// The quickest way in.
class const _ScanButton({required final VoidCallback? onTap})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    return CompanionTap(
      onTap: onTap,
      radius: scale(24),
      ground: colors.ink,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: scale(16),
          vertical: scale(28),
        ),
        child: Column(
          spacing: scale(6),
          children: [
            CompanionIcon(
              CompanionIcons.scan,
              size: scale(64),
              color: colors.onInk,
              stroke: 1.5,
            ),
            const SizedBox.shrink(),
            Text(
              l10n.connectScan,
              textAlign: TextAlign.center,
              style: context.type.dialog.copyWith(
                fontSize: scale(22),
                color: colors.onInk,
              ),
            ),
            Text(
              l10n.connectScanWhere,
              textAlign: TextAlign.center,
              style: context.type.label.copyWith(
                fontSize: scale(15),
                color: colors.onInkDim,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What the link is like, and what to do when it is not on.
class const _Link({required final ConnectState state}) extends StatelessWidget {
  static int _millis(int micros) =>
      (micros / Duration.microsecondsPerMillisecond).round();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final connect = context.read<ConnectCubit>();
    final ConnectState(:console, :chosen, :delay) = state;
    final notice = LinkNotice.of(l10n, console);
    final text = switch (console.link) {
      ConsoleLinkStatus.connecting => null,
      _ when state.isPretend => l10n.connectNotRealText,
      ConsoleLinkStatus.online => l10n.connectOnText(chosen!.name),
      // The title says which it is.
      _ => notice.text,
    };
    return Column(
      spacing: context.scale(12),
      children: [
        if (text != null)
          Text(
            text,
            textAlign: TextAlign.center,
            style: context.type.label.copyWith(color: context.colors.sub),
          ),
        // The console that the app plays itself has none.
        if (delay != null &&
            console.link == ConsoleLinkStatus.online &&
            !state.isPretend)
          Text(
            textAlign: TextAlign.center,
            l10n.connectDelay(_millis(delay.usual), _millis(delay.slowest)),
            style: context.type.value.copyWith(color: context.colors.sub),
          ),
        if (state.isPretend)
          CompanionButton(
            label: l10n.connectLeave,
            ground: CompanionButtonGround.raised,
            onPressed: () => unawaited(connect.forget(chosen!.id)),
          )
        else if (console.link == ConsoleLinkStatus.refused)
          CompanionButton(
            label: notice.stepLabel,
            ground: CompanionButtonGround.ink,
            onPressed: notice.step == LinkStep.pairAgain
                ? connect.pairAgain
                : () => unawaited(connect.tryAgain()),
          ),
      ],
    );
  }
}

/// Those this device is paired with, and those on the network.
class const _Consoles({required final ConnectState state})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final connect = context.read<ConnectCubit>();
    final ConnectState(:console, :chosen, :isBusy, :strangers) = state;
    final isOnline = console.link == ConsoleLinkStatus.online;
    // A real one that says nothing for a moment is still there.
    final hasReal =
        !state.isPretend &&
        (isOnline || console.link == ConsoleLinkStatus.quiet);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.spacing.gap,
      children: [
        Semantics(
          header: true,
          child: Text(
            l10n.connectPick,
            style: context.type.label.copyWith(
              fontSize: context.scale(15),
              color: context.colors.sub,
            ),
          ),
        ),
        for (final known in console.known)
          _ConsoleRow(
            name: known.name,
            isOn: isOnline && known.id == chosen?.id,
            onTap: isBusy || (isOnline && known.id == chosen?.id)
                ? null
                : () => unawaited(connect.choose(known.address)),
            onForget: () => unawaited(_askToForget(context, known)),
          ),
        for (final found in strangers)
          _ConsoleRow(
            name: found.name,
            onTap: isBusy
                ? null
                : () => unawaited(
                    connect.choose(ConsoleAddress(found.host, found.port)),
                  ),
          ),
        if (state.found.isEmpty && !hasReal) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              state.lookedLong ? l10n.connectNoneFound : l10n.connectLooking,
              style: context.type.label.copyWith(color: context.colors.sub),
            ),
          ),
          if (state.lookedLong) const LocalNetworkHint(),
        ],
      ],
    );
  }

  static Future<void> _askToForget(
    BuildContext context,
    KnownConsole console,
  ) async {
    final connect = context.read<ConnectCubit>();
    final forgets = await showCompanionDialog<bool>(
      context: context,
      builder: (_) => _ForgetDialog(name: console.name),
    );
    if (forgets ?? false) await connect.forget(console.id);
  }
}

class const _ForgetDialog({required final String name})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return CompanionDialog(
      title: l10n.connectForget(name),
      actions: [
        CompanionButton(
          label: l10n.cancel,
          ground: CompanionButtonGround.raised,
          onPressed: () => Navigator.pop(context),
        ),
        CompanionButton(
          label: l10n.connectForgetDo,
          ground: CompanionButtonGround.ink,
          onPressed: () => Navigator.pop(context, true),
        ),
      ],
      child: Text(
        l10n.connectForgetText,
        style: context.type.label.copyWith(color: context.colors.sub),
      ),
    );
  }
}

class const _ConsoleRow({
  required final String name,
  required final VoidCallback? onTap,
  final bool isOn = false,
  final VoidCallback? onForget,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return Row(
      spacing: context.spacing.gap,
      children: [
        Expanded(
          child: CompanionTap(
            onTap: onTap,
            radius: context.spacing.tileCorner,
            ground: colors.card,
            // The one that is on is no choice, and nothing is wrong with it.
            disabledOpacity: isOn ? 1 : .38,
            minSize: Size(44, scale(68)),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: scale(20),
                vertical: scale(8),
              ),
              child: Row(
                spacing: scale(14),
                children: [
                  CompanionIcon(
                    CompanionIcons.speaker,
                    size: scale(26),
                    color: colors.sub,
                    stroke: 1.8,
                  ),
                  Expanded(
                    child: Text(
                      name,
                      style: context.type.name.copyWith(fontSize: scale(18)),
                    ),
                  ),
                  if (isOn)
                    Text(
                      context.l10n.connectConnected,
                      style: context.type.label.copyWith(color: colors.sub),
                    )
                  else
                    CompanionIcon(
                      CompanionIcons.next,
                      size: scale(20),
                      color: colors.sub,
                      stroke: 2.2,
                    ),
                ],
              ),
            ),
          ),
        ),
        if (onForget case final onForget?)
          CompanionButton.icon(
            icon: CompanionIcons.remove,
            label: context.l10n.connectForget(name),
            onPressed: onForget,
          ),
      ],
    );
  }
}

/// For a network that hides the consoles.
class const _TypedAddress({
  required final bool isBusy,
  required final ConnectTrouble? trouble,
}) extends StatefulWidget {
  @override
  State<_TypedAddress> createState() => _TypedAddressState();
}

class _TypedAddressState extends State<_TypedAddress> {
  final TextEditingController _address = TextEditingController();

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _connect() =>
      unawaited(context.read<ConnectCubit>().chooseTyped(_address.text));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final field = ConnectField(
      controller: _address,
      label: l10n.connectAddress,
      hint: l10n.connectAddressHint,
      keyboardType: TextInputType.url,
      onSubmitted: (_) => _connect(),
    );
    final button = CompanionButton(
      label: widget.isBusy ? l10n.connectConnecting : l10n.connectDo,
      ground: CompanionButtonGround.raised,
      onPressed: widget.isBusy ? null : _connect,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(10),
      children: [
        // Beside the button a phone has no room for a whole address.
        if (context.isWide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: context.spacing.gap,
            children: [
              Expanded(child: field),
              button,
            ],
          )
        else ...[
          field,
          Align(alignment: AlignmentDirectional.centerStart, child: button),
        ],
        // Of a console in the list too: it is the last thing on the way down.
        if (widget.trouble case final trouble?) ConnectTroubleText(trouble),
      ],
    );
  }
}
