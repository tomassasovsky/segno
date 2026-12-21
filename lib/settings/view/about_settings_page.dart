import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/view/settings_fact_panel.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/system/controller_facts.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/system/view/console_licences_sheet.dart';
import 'package:segno/update/cubit/update_cubit.dart';

/// About (the SysAbout board): three blocks of facts the console read.
/// This console (its name, version, system image and serial), Connected
/// (the pedal board, the audio interface, the screens) and Licences.
///
/// **A fact this build did not read is left out, not drawn as a dash.** A
/// desktop is not a console, and a serial number that is not there is not a
/// serial number that is blank. The pedal board is the exception: its row
/// always shows, because a board that says nothing is the case someone
/// opens this page to see, and "Not connected" is then the fact.
///
/// Opened from the Updates page.
class AboutSettingsPage extends StatefulWidget {
  /// Creates an [AboutSettingsPage].
  const new({super.key});

  @override
  State<AboutSettingsPage> createState() => _AboutSettingsPageState();
}

class _AboutSettingsPageState extends State<AboutSettingsPage> {
  /// The one walk of the licence registry this page makes, counted for the
  /// notices row and handed to the notices panel when it opens:
  /// `LicenseRegistry.licenses` re-parses the whole NOTICES asset on every
  /// access.
  late final Future<List<ConsoleLicencePackage>> _licences;

  /// How many packages the registry carries, or null until the walk ends.
  int? _packages;

  @override
  void initState() {
    super.initState();
    unawaited(context.read<ConsoleFactsCubit>().load());
    _licences = readConsoleLicencePackages();
    unawaited(_countPackages());
  }

  Future<void> _countPackages() async {
    final packages = await _licences;
    if (mounted) setState(() => _packages = packages.length);
  }

  Future<void> _rename(String current) async {
    final l10n = context.l10n;
    final cubit = context.read<ConsoleFactsCubit>();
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
    await cubit.rename(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final facts = context.watch<ConsoleFactsCubit>().state;
    final update = context.watch<UpdateCubit>().state;
    final version = update.currentVersion;
    final pedal = context.watch<PedalCubit>().state;
    final engine = context.watch<AudioSetupCubit>().state.engineStatus;
    final controller = ControllerFacts.read(
      pedal: pedal,
      lastFlashed: facts.facts.lastFlashed,
    );
    final packages = _packages;
    // Only the board's own HELLO: the flasher's record is what the console
    // put there, not what the board says it runs.
    final firmware = controller.source == ControllerFactsSource.reported
        ? controller.firmware
        : null;
    final panels = facts.facts.panels;

    final thisConsole = <_Fact>[
      // A name hangs off the serial, so a build that read none has nothing
      // to rename and no name of its own to show.
      if (facts.facts.serial.isNotEmpty)
        (
          key: const Key('about_name'),
          label: l10n.aboutNameRow,
          value: facts.consoleName.isEmpty
              ? l10n.aboutDefaultName
              : facts.consoleName,
          trailing: SetupButton(
            key: const Key('about_rename'),
            label: l10n.aboutRename,
            onTap: () => unawaited(_rename(facts.consoleName)),
          ),
        ),
      if (version != null)
        (
          key: const Key('about_version'),
          label: l10n.aboutSegnoVersionRow,
          value: l10n.aboutVersionValue(
            '$version',
            update.channel == 'experimental'
                ? l10n.setupExperimental
                : l10n.setupStable,
          ),
          trailing: null,
        ),
      if (facts.facts.systemImage.isNotEmpty)
        (
          key: const Key('about_image'),
          label: l10n.aboutSystemImageRow,
          value: facts.facts.systemImage,
          trailing: null,
        ),
      if (facts.facts.serial.isNotEmpty)
        (
          key: const Key('about_serial'),
          label: l10n.aboutSerialRow,
          value: facts.facts.serial,
          trailing: null,
        ),
    ];
    final connected = <_Fact>[
      (
        key: const Key('about_pedal_board'),
        label: l10n.aboutPedalBoardRow,
        value: pedal.status == PedalLinkStatus.connected && firmware != null
            ? l10n.aboutPedalFirmwareValue(firmware)
            : controllerConnection(l10n, pedal.status),
        trailing: null,
      ),
      // Off the engine's own report: what the interface is running at, not
      // what was asked for.
      if (engine.isConnected && engine.deviceName.isNotEmpty)
        (
          key: const Key('about_interface'),
          label: l10n.aboutAudioInterfaceRow,
          value: engine.sampleRate > 0
              ? l10n.aboutInterfaceValue(
                  engine.deviceName,
                  l10n.sampleRateKhzLabel(engine.sampleRate),
                )
              : engine.deviceName,
          trailing: null,
        ),
      if (panels.isNotEmpty)
        (
          key: const Key('about_displays'),
          label: l10n.aboutScreenRow(panels.length),
          value: panels.join(', '),
          trailing: null,
        ),
    ];

    return SetupFrame(
      title: l10n.aboutTitle,
      body: Align(
        alignment: Alignment.topCenter,
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SetupBlock(
                  key: const Key('about_this_console'),
                  title: l10n.aboutThisConsolePanel,
                  gap: 0,
                  children: [
                    for (final (index, fact) in thisConsole.indexed)
                      SetupFactRow(
                        key: fact.key,
                        label: fact.label,
                        value: fact.value,
                        trailing: fact.trailing,
                        last: index == thisConsole.length - 1,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: SetupBlock(
                  key: const Key('about_connected'),
                  title: l10n.aboutConnectedBlock,
                  gap: 0,
                  children: [
                    for (final (index, fact) in connected.indexed)
                      SetupFactRow(
                        key: fact.key,
                        label: fact.label,
                        value: fact.value,
                        trailing: fact.trailing,
                        last: index == connected.length - 1,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: SetupBlock(
                  key: const Key('about_licenses'),
                  title: l10n.aboutLicensesPanel,
                  gap: 0,
                  children: [
                    SetupFactRow(
                      key: const Key('about_licence'),
                      label: l10n.aboutSegnoLicenceRow,
                      value: l10n.aboutLicenceValue,
                    ),
                    SetupFactRow(
                      key: const Key('about_notices'),
                      label: l10n.aboutNoticesRow,
                      // Null until the walk finishes, and null if it found
                      // nothing: "0 components" is a figure no one measured.
                      value: (packages ?? 0) == 0
                          ? null
                          : l10n.aboutNoticesCount(packages!),
                      last: true,
                      onTap: () => unawaited(
                        showConsoleLicences(context, packages: _licences),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One fact row's content, so the block can mark its last row.
typedef _Fact = ({Key key, String label, String? value, Widget? trailing});

/// The Connection row's value for the console board's link [status].
String controllerConnection(AppLocalizations l10n, PedalLinkStatus status) =>
    switch (status) {
      PedalLinkStatus.connected => l10n.aboutConnectionConnected,
      PedalLinkStatus.disconnected => l10n.aboutConnectionDisconnected,
      PedalLinkStatus.incompatible => l10n.aboutConnectionIncompatible,
    };

/// The Firmware row for [facts], shared by About and the Controller firmware
/// page: the version, and under it where it came from when that was not the
/// board itself.
class ControllerFirmwareRow extends StatelessWidget {
  /// Creates the Firmware row for [facts].
  const new({required this.facts, super.key});

  /// What the console knows about the board.
  final ControllerFacts facts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SettingsFactRow(
      key: const Key('controller_firmware'),
      label: l10n.aboutFirmwareRow,
      value: facts.firmware ?? l10n.aboutNotReported,
      caption: switch (facts.source) {
        ControllerFactsSource.reported => null,
        ControllerFactsSource.lastFlashed => l10n.aboutLastFlashedCaption,
        ControllerFactsSource.notReported => l10n.aboutNotReportedCaption,
      },
    );
  }
}

/// The Wire protocol row for [facts], shared by About and the Controller
/// firmware page.
class ControllerProtocolRow extends StatelessWidget {
  /// Creates the Wire protocol row for [facts].
  const new({required this.facts, super.key});

  /// What the console knows about the board.
  final ControllerFacts facts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SettingsFactRow(
      key: const Key('controller_protocol'),
      label: l10n.aboutWireProtocolRow,
      value: facts.protocol?.toString() ?? l10n.aboutNotReported,
    );
  }
}
