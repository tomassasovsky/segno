import 'dart:async';

import 'package:companion_repository/companion_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/companion/cubit/companion_cubit.dart';
import 'package:segno/companion/view/qr_picture.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';

/// Setup > Network > Phones and tablets (SEG-295): lets them connect, shows
/// the code that pairs one, and lists the paired ones.
class CompanionSettingsPage extends StatelessWidget {
  /// Creates a [CompanionSettingsPage] over the provided [CompanionRepository].
  const new({super.key});

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) =>
        CompanionCubit(repository: context.read<CompanionRepository>())
          ..pageOpened(),
    child: const CompanionSettingsView(),
  );
}

/// What a [CompanionSettingsPage] shows.
class CompanionSettingsView extends StatelessWidget {
  /// Creates a [CompanionSettingsView] over the provided [CompanionCubit].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<CompanionCubit>().state;
    final CompanionState(:status, :code) = state.companion;
    return PopScope(
      // The code ends when the player leaves, not when the page has slid
      // away: another visit may have begun by then, with a code of its own.
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) context.read<CompanionCubit>().pageClosed();
      },
      child: SetupFrame(
        title: context.l10n.companionTitle,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 46,
                    child: _ConnectionBlock(companion: state.companion),
                  ),
                  if (code != null && status == CompanionStatus.on) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 51,
                      child: _CodeBlock(
                        code: code,
                        link: state.companion.pairingLink,
                        timeLeft: state.codeTimeLeft ?? Duration.zero,
                        arrived: state.arrived?.name,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            Expanded(child: _DevicesBlock(companion: state.companion)),
          ],
        ),
      ),
    );
  }
}

/// The switch, then where devices find the console, or why they cannot.
class _ConnectionBlock extends StatelessWidget {
  const new({required this.companion});

  final CompanionState companion;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final CompanionState(:status, :addresses) = companion;
    final name = context.watch<ConsoleFactsCubit>().state.consoleName;
    void enable(bool enabled) =>
        unawaited(context.read<CompanionCubit>().setEnabled(enabled: enabled));
    return SetupBlock(
      key: const Key('companion_connection'),
      title: l10n.companionAllow,
      explain: l10n.companionExplain,
      help: l10n.companionAllowHelp,
      headRight: SetupSwitch(
        key: const Key('companion_switch'),
        semanticLabel: l10n.companionAllow,
        on: status != CompanionStatus.off,
        autofocus: true,
        onChanged: enable,
      ),
      children: switch (status) {
        CompanionStatus.off => const [],
        CompanionStatus.starting => [
          Text(l10n.companionStarting, style: SetupText.rowValue(context)),
        ],
        CompanionStatus.failed => [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    l10n.companionFailed,
                    key: const Key('companion_failed'),
                    style: SetupText.rowValue(context)
                        .copyWith(color: context.setupPalette.amber),
                  ),
                ),
              ),
              const SizedBox(width: 20),
              SetupButton(
                key: const Key('companion_retry'),
                label: l10n.networkTryAgain,
                onTap: () => enable(true),
              ),
            ],
          ),
        ],
        CompanionStatus.on => [
          Column(
            children: [
              SetupFactRow(
                key: const Key('companion_name'),
                label: l10n.aboutNameRow,
                value: name.isEmpty ? l10n.aboutDefaultName : name,
              ),
              SetupFactRow(
                key: const Key('companion_address'),
                label: l10n.companionAddress,
                value: addresses.isEmpty
                    ? l10n.companionNoAddress
                    : addresses.join('  ·  '),
                last: true,
              ),
            ],
          ),
        ],
      },
    );
  }
}

/// The code to scan or to type on a device, how long it holds, and the device
/// that came with one.
class _CodeBlock extends StatelessWidget {
  const new({
    required this.code,
    required this.link,
    required this.timeLeft,
    required this.arrived,
  });

  final String code;
  final String? link;
  final Duration timeLeft;
  final String? arrived;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.setupPalette;
    final arrived = this.arrived;
    final seconds = '${timeLeft.inSeconds % 60}'.padLeft(2, '0');
    return SetupCard(
      key: const Key('companion_code_block'),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.companionScan, style: SetupText.blockTitle(context)),
                const SizedBox(height: 4),
                Text(l10n.companionScanHelp, style: SetupText.help(context)),
                const SizedBox(height: 14),
                // Holds its line, so the page does not jump when a device
                // comes.
                Semantics(
                  liveRegion: true,
                  child: arrived == null
                      ? Text('', style: SetupText.rowLabel(context))
                      : Text(
                          l10n.companionArrived(arrived),
                          key: const Key('companion_arrived'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SetupText.rowLabel(context)
                              .copyWith(color: palette.green),
                        ),
                ),
                const Spacer(),
                const SizedBox(height: 14),
                Text(
                  l10n.companionTypeCode,
                  style: SetupText.rowValue(context),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '${code.substring(0, 3)} ${code.substring(3)}',
                    key: const Key('companion_code'),
                    // One digit after another, not a number of six.
                    semanticsLabel: code.split('').join(' '),
                    style: TextStyle(
                      fontSize: 84,
                      fontWeight: FontWeight.w800,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: palette.ink,
                      height: 1.15,
                    ),
                  ),
                ),
                Text(
                  l10n.companionCodeChanges('${timeLeft.inMinutes}:$seconds'),
                  key: const Key('companion_code_time'),
                  style: SetupText.help(context).copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 24),
          _LinkPicture(link: link),
        ],
      ),
    );
  }
}

/// The [link] to scan, or why there is none.
class _LinkPicture extends StatelessWidget {
  const new({required this.link});

  final String? link;

  static const double _side = 380;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Align(
      alignment: Alignment.topCenter,
      child: SizedBox.square(
        dimension: _side,
        child: switch (link) {
          final link? => QrPicture(
            key: const Key('companion_qr'),
            text: link,
            label: l10n.companionQr,
          ),
          // There is nowhere for the app to go.
          null => DecoratedBox(
            decoration: BoxDecoration(
              color: context.setupPalette.tag,
              borderRadius: BorderRadius.circular(QrPicture.corner),
            ),
            child: Center(
              child: Text(
                l10n.companionNoAddress,
                style: SetupText.rowValue(context),
              ),
            ),
          ),
        },
      ),
    );
  }
}

/// Every paired device, with Forget.
class _DevicesBlock extends StatelessWidget {
  const new({required this.companion});

  final CompanionState companion;

  @override
  Widget build(BuildContext context) {
    final CompanionState(:devices, :connected) = companion;
    return SetupBlock(
      key: const Key('companion_devices'),
      title: context.l10n.companionDevices,
      children: [
        Expanded(
          child: devices.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text(
                    context.l10n.companionNoDevices,
                    key: const Key('companion_no_devices'),
                    style: SetupText.rowValue(context),
                  ),
                )
              : ListView.builder(
                  padding: EdgeInsets.zero,
                  itemCount: devices.length,
                  itemBuilder: (context, index) => _DeviceRow(
                    device: devices[index],
                    isConnected: connected.contains(devices[index].id),
                    last: index == devices.length - 1,
                  ),
                ),
        ),
      ],
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const new({
    required this.device,
    required this.isConnected,
    required this.last,
  });

  final CompanionDevice device;
  final bool isConnected;
  final bool last;

  Future<void> _forget(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<CompanionCubit>();
    final confirmed = await showConfirmSheet(
      context,
      sheetKey: const Key('companion_forget_sheet'),
      title: l10n.companionForgetTitle(device.name),
      body: l10n.companionForgetBody,
      confirmLabel: l10n.companionForget,
      destructive: true,
    );
    if (confirmed) await cubit.forget(device.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toString();
    final day = DateFormat.yMMMMd(locale).format(device.pairedAt);
    return SetupFactRow(
      key: Key('companion_device_${device.id}'),
      label: device.name,
      sub: l10n.companionPairedOn(day),
      last: last,
      trailing: Row(
        children: [
          if (isConnected) ...[
            SetupStatus(label: l10n.networkConnected, ok: true),
            const SizedBox(width: 30),
          ],
          SetupButton(
            key: Key('companion_forget_${device.id}'),
            label: l10n.companionForget,
            onTap: () => unawaited(_forget(context)),
          ),
        ],
      ),
    );
  }
}
