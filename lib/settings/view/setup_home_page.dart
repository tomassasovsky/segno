import 'dart:async';

import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_labels.dart';
import 'package:segno/looper/view/tempo_labels.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/settings/setup_destination.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/settings/view/setup_tile_art.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/wifi/cubit/wifi_cubit.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:wifi_repository/wifi_repository.dart';

/// The Setup home (SetupHome board): ten category tiles in two rows of
/// five, each its picture, its name and what it is set to now. A tile opens
/// its page, whose back comes here with the tile still focused.
///
/// Owns the [WifiCubit] the Network tile reads, which reads the radio when
/// the home opens and when the Network page closes.
class SetupHomePage extends StatelessWidget {
  /// Creates a [SetupHomePage].
  const new({super.key});

  /// The tiles in a row.
  static const int columns = 5;

  /// The gap between two tiles.
  static const double gap = 16;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) {
      final wifi = WifiCubit(
        log: AppLog.sink,
        repository: context.read<WifiRepository>(),
      );
      unawaited(wifi.load());
      return wifi;
    },
    child: const _SetupHomeView(),
  );
}

class _SetupHomeView extends StatefulWidget {
  const new();

  @override
  State<_SetupHomeView> createState() => _SetupHomeViewState();
}

class _SetupHomeViewState extends State<_SetupHomeView> {
  @override
  void initState() {
    super.initState();
    // The Storage tile's figures and its session count are read fresh each
    // visit, as the Storage page and the Library read them.
    unawaited(context.read<ConsoleFactsCubit>().load());
    unawaited(context.read<SessionCubit>().refreshSessions());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupFrame(
      title: l10n.setupTitle,
      leading: SetupLeading.close,
      padding: const EdgeInsets.all(24),
      trailing: Text(
        l10n.setupHint,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 22,
          color: context.setupPalette.dim,
          height: 1.2,
        ),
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

  /// Opens the page. The network can be another one when it closes.
  Future<void> _open(Future<void> Function() open) async {
    await open();
    if (!mounted || widget.destination != SetupDestination.network) return;
    await context.read<WifiCubit>().load();
  }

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
            onActivate: open == null ? null : () => unawaited(_open(open)),
            child: SetupCard(
              focused: _focused,
              edge: context.setupPalette.tileEdge,
              ground: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: context.setupPalette.tileGround,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    // Centred in the space over the name, as the board
                    // centres it; scaled down only on a screen smaller than
                    // the console's, where the tile is narrower than the art.
                    child: Center(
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
                  ),
                  const SizedBox(height: 10),
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      color: context.setupPalette.ink,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 21,
                      color: context.setupPalette.muted,
                      // The board's normal line height: 25 px.
                      height: 25 / 21,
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

/// What a tile's line says the destination is set to now. Every tile has
/// one, so every name sits on one baseline.
String _summary(BuildContext context, SetupDestination destination) {
  final l10n = context.l10n;
  switch (destination) {
    case SetupDestination.appearance:
      final appearance = context.watch<AppearanceCubit>().state;
      final view = switch (appearance.trackView) {
        TrackView.meters => l10n.appearanceTrackViewMeters,
        TrackView.rings => l10n.appearanceTrackViewRings,
        TrackView.waves => l10n.appearanceTrackViewWaves,
      };
      // How Setup opens is named only while it can be chosen.
      if (!setupSheetEnabled) return view;
      return l10n.setupAppearanceSummaryOf(
        view,
        switch (appearance.setupOpensAs) {
          SetupOpensAs.sheet => l10n.setupAppearanceOpensSheet,
          SetupOpensAs.fullScreen => l10n.setupAppearanceOpensFull,
        },
      );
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
    case SetupDestination.io:
      return l10n.setupInputsInUse(
        context.select<LooperBloc, int>((bloc) => inputsInUse(bloc.state)),
      );
    case SetupDestination.sounds:
      return l10n.setupSoundsSaved(
        context.select<FxPresetsCubit, int>((cubit) => cubit.state.length),
      );
    case SetupDestination.midi:
      final source = context.select<LooperBloc, TempoSource>(
        (bloc) => clockOwnsTempo(bloc.state)
            ? TempoSource.external
            : bloc.state.transport.tempoSource,
      );
      return switch (source) {
        TempoSource.external => l10n.setupTempoFromClock,
        TempoSource.manual => l10n.setupTempoTyped,
        TempoSource.tapped => l10n.setupTempoTapped,
        TempoSource.derived => l10n.setupTempoFromLoop,
        TempoSource.none => l10n.setupNoTempo,
      };
    case SetupDestination.displays:
      final level = context.select<DisplayBrightnessCubit, double>(
        (cubit) => cubit.state.levelOf(DisplayRole.main),
      );
      return l10n.setupBrightnessSummary((level * 100).round());
    case SetupDestination.network:
      final (settled, failed, ssid, wired) = context
          .select<WifiCubit, (bool, bool, String, bool)>(
            (cubit) => (
              cubit.state.settled,
              cubit.state.errorMessage != null,
              cubit.state.status.connected ? cubit.state.status.ssid : '',
              cubit.state.status.wired?.connected ?? false,
            ),
          );
      if (!settled) return failed ? l10n.setupNotAvailable : l10n.setupChecking;
      if (ssid.isNotEmpty) return ssid;
      return wired ? l10n.networkWiredLabel : l10n.setupNotConnected;
    case SetupDestination.storage:
      final (storage, reading) = context
          .select<ConsoleFactsCubit, (StorageUsage?, bool)>(
            (cubit) => (
              cubit.state.hasStorage ? cubit.state.storage : null,
              cubit.state.supported && !cubit.state.settled,
            ),
          );
      if (storage != null) {
        return l10n.setupStorageFree(
          (storage.freeBytes * 100 / _total(storage)).round(),
        );
      }
      return reading ? l10n.setupChecking : l10n.setupNotAvailable;
    case SetupDestination.updates:
      final (
        supported,
        phase,
        progress,
      ) = context.select<UpdateCubit, (bool, UpdatePhase, double)>(
        (cubit) =>
            (cubit.state.supported, cubit.state.phase, cubit.state.progress),
      );
      if (!supported) return l10n.setupNotAvailable;
      return switch (phase) {
        UpdatePhase.idle => l10n.setupNotCheckedYet,
        UpdatePhase.checking => l10n.setupChecking,
        UpdatePhase.upToDate => l10n.setupUpToDate,
        UpdatePhase.available => l10n.setupUpdateAvailable,
        UpdatePhase.downloading => l10n.setupUpdateDownloading(
          (progress * 100).round(),
        ),
        UpdatePhase.staged => l10n.setupUpdateReady,
        UpdatePhase.interrupted => l10n.setupUpdatePaused,
        UpdatePhase.error => l10n.setupUpdateFailed,
      };
  }
}

/// How many of the open interface's inputs the tracks record: each input a
/// lane records, counted once. None while no interface is open.
@visibleForTesting
int inputsInUse(LooperState state) {
  final status = state.status;
  if (!status.isConnected || !status.devicePresent) return 0;
  return {
    for (final track in state.tracks)
      for (final lane in track.lanes)
        if (lane.inputChannel >= 0 && lane.inputChannel < status.inputChannels)
          lane.inputChannel,
  }.length;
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
    case SetupDestination.midi:
      // The tempo of the clock coming in; nothing while none is.
      final clock = context.select<LooperBloc, double?>(
        (bloc) => bloc.state.transport.tempoSource == TempoSource.external
            ? bloc.state.transport.tempoBpm
            : null,
      );
      return [if (clock != null) l10n.setupBpmIn(tempoFigure(clock))];
    case SetupDestination.displays:
      final level = context.select<DisplayBrightnessCubit, double>(
        (cubit) => cubit.state.levelOf(DisplayRole.main),
      );
      return ['$level'];
    case SetupDestination.storage:
      final storage = context.select<ConsoleFactsCubit, StorageUsage?>(
        (cubit) => cubit.state.hasStorage ? cubit.state.storage : null,
      );
      final sessions = context.select<SessionCubit, int>(
        (cubit) => cubit.state.sessions.length,
      );
      final count = l10n.setupSessionsCount(sessions);
      if (storage == null) return [count];
      final total = _total(storage);
      int gb(int bytes) => (bytes / 1e9).round();
      return [
        count,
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
    case SetupDestination.network:
      return const [];
  }
}
