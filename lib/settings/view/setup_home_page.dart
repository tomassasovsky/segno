import 'dart:async';

import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/appliance/power_off/power_host.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/setup_destination.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/setup_tile_art.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:settings_repository/settings_repository.dart';

/// The Setup home (SetupHome board): ten category tiles in two rows of
/// five, each its picture, its name and what it is set to now. A tile opens
/// its page, whose back comes here with the tile still focused.
class SetupHomePage extends StatefulWidget {
  /// Creates a [SetupHomePage].
  ///
  /// [powerAvailable] decides whether the band carries Power; it defaults to
  /// whether this is the console, the one place a power-off halts anything.
  const new({this.powerAvailable, super.key});

  /// Whether Power is shown; null reads the [ApplianceHost] the app
  /// provides.
  final bool? powerAvailable;

  /// The tiles in a row.
  static const int columns = 5;

  /// The gap between two tiles.
  static const double gap = 16;

  @override
  State<SetupHomePage> createState() => _SetupHomePageState();
}

class _SetupHomePageState extends State<SetupHomePage> {
  @override
  void initState() {
    super.initState();
    // The Storage tile's figures are read fresh each visit, as the Storage
    // page reads them.
    unawaited(context.read<ConsoleFactsCubit>().load());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final power =
        widget.powerAvailable ?? context.read<ApplianceHost>().isConsole;
    return SetupFrame(
      title: l10n.setupTitle,
      leading: SetupLeading.close,
      padding: const EdgeInsets.all(24),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              l10n.setupHint,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 22,
                color: SetupPalette.dim,
                height: 1.2,
              ),
            ),
          ),
          if (power) ...[const SizedBox(width: 24), const _PowerButton()],
        ],
      ),
      body: Column(
        children: [
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) const SizedBox(height: SetupHomePage.gap),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (
                    var column = 0;
                    column < SetupHomePage.columns;
                    column++
                  ) ...[
                    if (column > 0) const SizedBox(width: SetupHomePage.gap),
                    Expanded(
                      child: SetupTile(
                        destination: SetupDestination
                            .values[row * SetupHomePage.columns + column],
                        autofocus: row == 0 && column == 1,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Power, kept in the band from the Settings it replaces: a 64 px outlined
/// button with the power glyph. The board draws no Power; the console needs
/// one on screen.
class _PowerButton extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: context.l10n.settingsPower,
    excludeSemantics: true,
    child: SetupFocusable(
      key: const Key('setup_power'),
      onActivate: () => requestPower(context),
      child: Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: SetupPalette.line, width: 2),
        ),
        alignment: Alignment.center,
        child: const CustomPaint(
          size: Size.square(32),
          painter: SvgStrokePainter(
            d: 'M12 3v9M18.4 6.6a9 9 0 1 1-12.8 0',
            stroke: 2.6,
            color: SetupPalette.ink,
          ),
        ),
      ),
    ),
  );
}

/// One Setup home tile: the picture centred in the space over the name
/// (32 bold) and the line under it (21, muted), on the tile's dark
/// gradient. The encoder's focus turns its edge sky.
class SetupTile extends StatefulWidget {
  /// Creates a [SetupTile] for [destination].
  const new({required this.destination, this.autofocus = false, super.key});

  /// Where the tile leads.
  final SetupDestination destination;

  /// Whether the tile takes focus when the home opens.
  final bool autofocus;

  @override
  State<SetupTile> createState() => _SetupTileState();
}

class _SetupTileState extends State<SetupTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final destination = widget.destination;
    final name = destination.label(context.l10n);
    final summary = _summary(context, destination);
    final open = destination.open;
    return MergeSemantics(
      key: Key('setup_tile_${destination.key}'),
      child: Semantics(
        button: true,
        enabled: open != null,
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: SetupFocusable(
            autofocus: widget.autofocus && open != null,
            onActivate: open == null ? null : () => unawaited(open()),
            child: SetupCard(
              focused: _focused,
              edge: SetupPalette.tileEdge,
              ground: const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: SetupPalette.tileGround,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    // Scaled down only on a screen smaller than the
                    // console's, where the tile is narrower than the art.
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: ExcludeSemantics(
                        child: SetupTileArt(
                          destination: destination,
                          lines: _artLines(context, destination),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      color: SetupPalette.ink,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 21,
                      color: SetupPalette.muted,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What a tile's line says the destination is set to now. A destination
/// with nothing to report from here keeps the line empty, so every name
/// stays on one baseline.
String _summary(BuildContext context, SetupDestination destination) {
  final l10n = context.l10n;
  switch (destination) {
    case SetupDestination.loop:
      final mode = context.select<LooperBloc, LooperMode>(
        (bloc) => bloc.state.transport.looperMode,
      );
      final timing = context.select<RecordTimingCubit, RecordTiming>(
        (cubit) => cubit.state.defaultTiming,
      );
      final name = switch (mode) {
        LooperMode.multi => l10n.looperModeMultiLabel,
        LooperMode.sync => l10n.looperModeSyncLabel,
        LooperMode.song => l10n.looperModeSongLabel,
        LooperMode.band => l10n.looperModeBandLabel,
        LooperMode.free => l10n.looperModeFreeLabel,
      };
      final rule = switch (timing) {
        RecordTiming.immediately => l10n.setupStartsAtOnce,
        RecordTiming.loopStart => l10n.setupStartsAtLoopEnd,
        RecordTiming.bar => l10n.setupStartsOnBar,
        RecordTiming.half ||
        RecordTiming.quarter ||
        RecordTiming.eighth ||
        RecordTiming.sixteenth => l10n.setupStartsOnNote(
          recordTimingLabels(l10n)[timing]!,
        ),
      };
      return l10n.setupLoopSummary(name, rule);
    case SetupDestination.pedals:
      final connected = context.select<PedalCubit, bool>(
        (cubit) => cubit.state.status == PedalLinkStatus.connected,
      );
      return connected ? l10n.setupConnected : l10n.setupNotConnected;
    case SetupDestination.sounds:
      return l10n.setupSoundsSaved(
        context.select<FxPresetsCubit, int>((cubit) => cubit.state.length),
      );
    case SetupDestination.displays:
      final level = context.select<DisplayBrightnessCubit, double>(
        (cubit) => cubit.state.levelOf(DisplayRole.main),
      );
      return l10n.setupBrightnessSummary((level * 100).round());
    case SetupDestination.storage:
      final storage = context.select<ConsoleFactsCubit, StorageUsage?>(
        (cubit) => cubit.state.hasStorage ? cubit.state.storage : null,
      );
      if (storage == null) return '';
      return l10n.setupStorageFree(
        (storage.freeBytes * 100 / _total(storage)).round(),
      );
    case SetupDestination.updates:
      final phase = context.select<UpdateCubit, UpdatePhase>(
        (cubit) => cubit.state.phase,
      );
      return switch (phase) {
        UpdatePhase.upToDate => l10n.setupUpToDate,
        UpdatePhase.available || UpdatePhase.staged => l10n.setupUpdateReady,
        _ => '',
      };
    case SetupDestination.appearance:
    case SetupDestination.io:
    case SetupDestination.midi:
    case SetupDestination.network:
      return '';
  }
}

/// The disk's whole size: everything on it and what is free.
int _total(StorageUsage storage) =>
    storage.sessionBytes +
    storage.captureBytes +
    storage.pluginBytes +
    storage.systemBytes +
    storage.freeBytes;

/// The words drawn into a tile's picture.
List<String> _artLines(BuildContext context, SetupDestination destination) {
  final l10n = context.l10n;
  switch (destination) {
    case SetupDestination.loop:
      // The picture's position in the bar, as the board draws it.
      return const ['3.2'];
    case SetupDestination.displays:
      final level = context.select<DisplayBrightnessCubit, double>(
        (cubit) => cubit.state.levelOf(DisplayRole.main),
      );
      return ['$level'];
    case SetupDestination.storage:
      final storage = context.select<ConsoleFactsCubit, StorageUsage?>(
        (cubit) => cubit.state.hasStorage ? cubit.state.storage : null,
      );
      if (storage == null) return const [];
      final total = _total(storage);
      int gb(int bytes) => (bytes / 1e9).round();
      return [
        '',
        l10n.setupStorageFreeOf(gb(storage.freeBytes), gb(total)),
        '${1 - storage.freeBytes / total}',
      ];
    case SetupDestination.updates:
      final version = context.select<UpdateCubit, String?>(
        (cubit) => cubit.state.currentVersion?.toString(),
      );
      return [if (version != null) l10n.setupVersion(version)];
    case SetupDestination.appearance:
    case SetupDestination.pedals:
    case SetupDestination.io:
    case SetupDestination.sounds:
    case SetupDestination.midi:
    case SetupDestination.network:
      return const [];
  }
}
