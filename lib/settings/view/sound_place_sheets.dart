import 'dart:async';
import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/common/console_rename_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/settings/view/sound_line.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// How long the sheet's foot takes to change between its two states.
/// Keep's button opens first; its word shows once the button is full width.
const Duration _morph = Duration(milliseconds: 240);

/// The part of [_morph] the foot moves in; Keep's word fades in the rest.
const double _morphMove = 2 / 3;

/// Opens [preset]'s sheet (`MySoundsPut`): a tap on a place plays the sound
/// there, Keep leaves it and anything else takes it off again; Rename and
/// Delete are at its foot.
Future<void> showSoundPlaceSheet(
  BuildContext context, {
  required FxUserPreset preset,
}) => _showPlacesSheet(
  context,
  builder: (_) => BlocProvider(
    // Closed with the sheet, which ends a sound still playing.
    create: (context) => FxCubit(
      repository: context.read<LooperRepository>(),
      settings: context.read<SettingsRepository>(),
      persistence: context.read<FxChainPersistence>(),
    ),
    child: _SoundPlaceSheet(preset: preset),
  ),
);

/// Opens Save a new sound (`MySoundsSave`): a tap on a place names its
/// effects and saves them.
Future<void> showSaveSoundSheet(BuildContext context) =>
    _showPlacesSheet(context, builder: (_) => const _SaveSoundSheet());

/// The page's bottom sheet, up from the edge as the keyboard comes.
Future<void> _showPlacesSheet(
  BuildContext context, {
  required WidgetBuilder builder,
}) => showModalBottomSheet<void>(
  context: context,
  barrierColor: context.setupPalette.bottomSheetScrim,
  backgroundColor: context.stagePalette.clear,
  elevation: 0,
  enableDrag: false,
  isScrollControlled: true,
  // Material caps a bottom sheet at 640 wide.
  constraints: const BoxConstraints(),
  builder: builder,
);

class _SoundPlaceSheet extends StatefulWidget {
  const new({required this.preset});

  final FxUserPreset preset;

  @override
  State<_SoundPlaceSheet> createState() => _SoundPlaceSheetState();
}

class _SoundPlaceSheetState extends State<_SoundPlaceSheet> {
  late final FxCubit _fx = context.read<FxCubit>();

  /// The sound, as it was last saved: a rename shows, and a deleted one
  /// stays drawn while the sheet closes.
  late FxUserPreset _preset = widget.preset;

  /// The place tapped last, or null.
  FxDestination? _place;

  /// The taps, one after the other: a sound leaves one place before it
  /// plays on the next.
  Future<void> _work = Future.syncValue(null);

  bool _keeping = false;

  /// The sheet is on its way out: nothing more is put anywhere.
  bool _left = false;

  FxSavedChoice get _choice => FxSavedChoice(_preset);

  @override
  void initState() {
    super.initState();
    final places = SoundPlaces.of(context.read<LooperBloc>().state);
    _fx.weighPlaces({
      for (final place in places.all)
        place.address!: readFxChain(context, place.address!),
    }, _preset.entries);
  }

  /// Whether the sound is put on [place] at once. A track with nothing
  /// recorded, or recording its first take, is left alone until Keep, as
  /// the add sheet leaves it.
  bool _plays(LooperState rig, FxDestination place) =>
      place.kind == FxDestinationKind.output || fxCanTest(rig, place.address!);

  void _tap(FxDestination place) {
    if (_keeping || _left || place == _place) return;
    setState(() => _place = place);
    _work = _work.then((_) => _put(place));
  }

  /// Takes the sound off where it plays and plays it on [place], unless the
  /// player has moved on.
  Future<void> _put(FxDestination place) async {
    bool current() => mounted && !_left && _place == place;
    if (!current()) return;
    final playing = _fx.state.trying != null ? _fx.state.destination : null;
    if (playing == place) return;
    final stopped = await _fx.stopTrial();
    if (!mounted || _left) return;
    if (playing != null &&
        !stopped.committed &&
        stopped.status != FxEditStatus.unchanged) {
      // It still plays where it was.
      setState(() => _place = playing);
      return notifyFxEditResult(context, stopped);
    }
    if (_place != place) return;
    _fx.show(place);
    if (!_plays(context.read<LooperBloc>().state, place)) return;
    final plays = await tryFxChoice(
      context,
      destination: place,
      choice: _choice,
    );
    if (plays) return;
    await _fx.stopTrial();
    if (current()) setState(() => _place = null);
  }

  Future<void> _keep() async {
    if (_keeping) return;
    setState(() => _keeping = true);
    await _work;
    if (!mounted || _left) return;
    final place = _place;
    final kept =
        place != null &&
        await keepFxChoice(
          context,
          destination: place,
          entries: readFxChain(context, place.address!),
          choice: _choice,
        );
    if (!mounted || _left) return;
    if (kept) return Navigator.of(context).pop();
    setState(() {
      _keeping = false;
      _place = null;
    });
  }

  /// The sheet closed, however it did: a sound not kept comes off.
  void _leave() {
    _left = true;
    unawaited(_fx.stopTrial());
  }

  /// Renames the sound with the console keyboard. A name another sound has
  /// asks first, as saving under it does; Replace leaves this one alone
  /// with the name, and another name starts from [typed], the one refused.
  Future<void> _rename({String? typed}) async {
    final l10n = context.l10n;
    final presets = context.read<FxPresetsCubit>();
    final id = _preset.id;
    final name = await showConsoleRenameSheet(
      context,
      title: l10n.fxRenameSoundTitle,
      subtitle: _preset.name,
      current: typed ?? _preset.name,
      fieldLabel: l10n.fxPresetNameField,
    );
    if (name == null || !mounted) return;
    final taken = fxPresetNamed([
      for (final preset in presets.state)
        if (preset.id != id) preset,
    ], name);
    if (taken != null) {
      final replace = await showSystemSheet<bool>(
        context,
        builder: (_) => FxReplaceSoundSheet(name: taken.name),
      );
      if (replace == null || !mounted) return;
      if (!replace) return await _rename(typed: name);
    }
    try {
      await presets.rename(id, name, replacing: taken?.id);
    } on Object {
      if (mounted) showStorageFailed(context, AppNoticeId.fxPreset);
    }
  }

  Future<void> _delete() async {
    final l10n = context.l10n;
    final presets = context.read<FxPresetsCubit>();
    final sure = await showConfirmSheet(
      context,
      title: l10n.fxDeleteSoundTitle(_preset.name),
      body: l10n.fxDeleteSoundBody,
      confirmLabel: l10n.fxSoundDelete,
      destructive: true,
    );
    if (!sure || !mounted) return;
    try {
      await presets.remove(_preset.id);
    } on Object {
      if (mounted) showStorageFailed(context, AppNoticeId.fxPreset);
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final fx = context.watch<FxCubit>().state;
    final place = _place;
    return BlocListener<FxPresetsCubit, List<FxUserPreset>>(
      listener: (_, saved) {
        final preset = saved.where((p) => p.id == _preset.id).firstOrNull;
        if (preset != null) setState(() => _preset = preset);
      },
      child: PopScope(
        onPopInvokedWithResult: (popped, _) {
          if (popped) _leave();
        },
        child: _PlacesSheet(
          key: const Key('sound_place_sheet'),
          pedals: _preset.entries,
          title: _preset.name,
          hint: l10n.setupSoundsPlaceHint,
          tile: (destination) => _PlaceTile(
            key: ValueKey(destination),
            destination: destination,
            chosen: destination == place,
            adding: _preset,
            trialSlots: fx.trialSlots,
            fits: fx.fitsAt[destination.address] ?? true,
            onTap: () => _tap(destination),
          ),
          foot: _PlaceFoot(
            sound: _preset.name,
            place: place,
            playing:
                fx.trying != null && place != null && fx.destination == place,
            onRename: () => unawaited(_rename()),
            onDelete: () => unawaited(_delete()),
            onCancel: () => Navigator.of(context).pop(),
            onKeep: _keeping ? null : () => unawaited(_keep()),
          ),
        ),
      ),
    );
  }
}

class _SaveSoundSheet extends StatelessWidget {
  const new();

  Future<void> _save(
    BuildContext context,
    FxDestination place,
    String name,
  ) async {
    final entries = readFxChain(context, place.address!);
    final groups = fxChainGroups(entries);
    final rack = groups.length == 1 ? groups.single.rack : null;
    final saved = await saveFxSound(
      context,
      entries: entries,
      suggested: rack?.name ?? name,
      art: rack?.art,
      overStage: false,
    );
    if (saved != null && context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final places = _watchPlaces(context);
    final nothing = places.all.every(
      (place) => watchFxChain(context, place.address!).isEmpty,
    );
    return _PlacesSheet(
      key: const Key('sound_save_sheet'),
      title: l10n.setupSoundsSaveNew,
      hint: nothing ? l10n.setupSoundsNothingToSave : l10n.setupSoundsSaveHint,
      tile: (destination) => Builder(
        key: ValueKey(destination),
        builder: (context) {
          final name = watchFxPanelName(context, destination);
          return _PlaceTile(
            destination: destination,
            onTap: watchFxChain(context, destination.address!).isEmpty
                ? null
                : () => unawaited(_save(context, destination, name)),
          );
        },
      ),
      foot: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          SoundButton(
            key: const Key('sound_sheet_cancel'),
            label: l10n.cancel,
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }
}

/// The places the rig has now, watched.
SoundPlaces _watchPlaces(BuildContext context) =>
    context.select<LooperBloc, SoundPlaces>((b) => SoundPlaces.of(b.state));

/// Every place a sound can go: the inputs and instruments, the tracks with
/// All tracks after them, and the outputs.
class SoundPlaces extends Equatable {
  /// The places [rig] has. The right of a stereo pair is its left's place,
  /// and an input the interface keeps for itself is none.
  factory of(LooperState rig) {
    final present = rig.status.isConnected && rig.status.devicePresent;
    final pairs = rig.inputSetup.pairs;
    return SoundPlaces._(
      inputs: [
        if (present) ...[
          for (var input = 0; input < rig.status.inputChannels; input++)
            if (!(input.isOdd && pairs.containsKey(input - 1)) &&
                rig.status.excludedInputMask & (1 << input) == 0)
              FxDestination.liveInput(input),
          for (final source in rig.liveSources)
            if (source.kind == LiveSourceKind.instrument)
              FxDestination.liveInput(source.source),
        ],
      ],
      tracks: [
        for (final track in rig.tracks)
          FxDestination.recordedTrack(track.channel),
      ],
      outputs: [
        if (present)
          for (var bus = 0; bus < rig.outputBusCount; bus++)
            FxDestination.output(bus),
      ],
    );
  }

  const new _({
    required this.inputs,
    required this.tracks,
    required this.outputs,
  });

  /// The live inputs, then the instruments.
  final List<FxDestination> inputs;

  /// The tracks, without All tracks.
  final List<FxDestination> tracks;

  /// The outputs.
  final List<FxDestination> outputs;

  /// Every place.
  Iterable<FxDestination> get all => [
    ...inputs,
    ...tracks,
    const FxDestination.allTracks(),
    ...outputs,
  ];

  @override
  List<Object?> get props => [inputs, tracks, outputs];
}

/// The sheet both flows share, 620 high whatever it shows: the sound's
/// [pedals] with a [title] and a [hint], the places in three columns, and
/// the [foot].
class _PlacesSheet extends StatelessWidget {
  const new({
    required this.title,
    required this.hint,
    required this.tile,
    required this.foot,
    this.pedals = const [],
    super.key,
  });

  final List<TrackEffect> pedals;
  final String title;
  final String hint;

  /// Draws one place.
  final Widget Function(FxDestination destination) tile;

  /// The 64-high row at the foot.
  final Widget foot;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final places = _watchPlaces(context);
    return Material(
      type: MaterialType.transparency,
      child: DefaultTextStyle.merge(
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: context.stagePalette.ink,
        ),
        child: Container(
          height: 620,
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(28, 28, 28, 28),
          decoration: BoxDecoration(
            color: context.stagePalette.panel,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(
              top: BorderSide(color: context.stagePalette.edge, width: 2),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 104,
                child: Row(
                  children: [
                    if (pedals.isNotEmpty) ...[
                      SoundPedals(
                        entries: pedals,
                        size: const Size(62, 96),
                        gap: 18,
                        max: 6,
                      ),
                      const SizedBox(width: 18),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 6,
                        children: [
                          SoundLine(
                            [title],
                            minSize: 28,
                            style: TextStyle(
                              color: context.stagePalette.ink,
                              fontSize: 38,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          SoundLine(
                            [hint],
                            minSize: 20,
                            style: TextStyle(
                              color: context.stagePalette.muted,
                              fontSize: 24,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Expanded(
                // Each column takes 4 a side for its tiles' rings, out of
                // the 24 between two columns.
                child: OverflowBox(
                  alignment: Alignment.topCenter,
                  maxWidth: MediaQuery.sizeOf(context).width - 56 + 8,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 24 - 8,
                    children: [
                      Expanded(
                        flex: 420,
                        child: _PlaceColumn(
                          title: l10n.soundLiveInputs,
                          across: 2,
                          tiles: [for (final p in places.inputs) tile(p)],
                        ),
                      ),
                      Expanded(
                        flex: 1148,
                        child: _PlaceColumn(
                          title: l10n.signalSectionTracks,
                          across: 4,
                          tiles: [for (final p in places.tracks) tile(p)],
                          last: tile(const FxDestination.allTracks()),
                        ),
                      ),
                      Expanded(
                        flex: 272,
                        child: _PlaceColumn(
                          title: l10n.soundOutputs,
                          across: 1,
                          tiles: [for (final p in places.outputs) tile(p)],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(height: 64, child: foot),
            ],
          ),
        ),
      ),
    );
  }
}

/// One column of places: its title, then [tiles] so many [across] with
/// [last] under them at full width. Three rows show; more scroll.
class _PlaceColumn extends StatelessWidget {
  const new({
    required this.title,
    required this.across,
    required this.tiles,
    this.last,
  });

  final String title;
  final int across;
  final List<Widget> tiles;
  final Widget? last;

  static const double _gap = 8;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: 32 - 4,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: SoundLine(
            [title.toUpperCase()],
            minSize: 14,
            style: TextStyle(
              color: context.stagePalette.muted,
              fontSize: 18,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.4,
            ),
          ),
        ),
      ),
      Flexible(
        child: SizedBox(
          height: 3 * _PlaceTile.height + 2 * _gap + 8,
          child: ScrollEdgeFade(
            axis: Axis.vertical,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: _gap,
                children: [
                  for (var row = 0; row < tiles.length; row += across)
                    Row(
                      spacing: _gap,
                      children: [
                        for (var i = row; i < row + across; i++)
                          Expanded(
                            child: i < tiles.length
                                ? tiles[i]
                                : const SizedBox.shrink(),
                          ),
                      ],
                    ),
                  ?last,
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// A place: its name over its effects, sky while the sound is on it. One
/// that cannot be tapped is dimmed.
class _PlaceTile extends StatelessWidget {
  const new({
    required this.destination,
    required this.onTap,
    this.chosen = false,
    this.adding,
    this.trialSlots = const {},
    this.fits = true,
    super.key,
  });

  final FxDestination destination;

  /// Null for a place with nothing to do.
  final VoidCallback? onTap;

  final bool chosen;

  /// The sound a tap puts here, or null on the Save sheet.
  final FxUserPreset? adding;

  /// The slots on the chain that are the sound playing, not the place's own.
  final Set<String> trialSlots;

  /// Whether the engine has room for [adding] here.
  final bool fits;

  static const double height = 96;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = watchFxPanelName(context, destination);
    final chain = [
      for (final fx in watchFxChain(context, destination.address!))
        if (!trialSlots.contains(fx.slotId)) fx,
    ];
    final groups = fxChainGroups(chain);
    final adding = this.adding;
    // Why the sound cannot go here.
    final off = adding == null || chosen
        ? null
        : chain.length + adding.entries.length > kTrackEffectMax
        ? l10n.setupSoundsNoRoom
        : fits
        ? null
        : l10n.setupSoundsNoPower;
    final onTap = off == null ? this.onTap : null;
    final effects = off != null
        ? [off]
        : chosen && adding != null
        ? [
            if (groups.isNotEmpty)
              l10n.setupSoundsAdding(
                l10n.fxModuleCount(groups.length),
                adding.name,
              ),
            if (groups.isNotEmpty) '+ ${adding.name}' else adding.name,
          ]
        : groups.isEmpty
        ? [l10n.setupSoundsNoEffects]
        : soundNameOptions(l10n, [
            for (final group in groups) fxGroupName(l10n, group),
          ]);
    return StageTap(
      semanticLabel: '$name, ${effects.first}',
      selected: adding == null ? null : chosen,
      borderRadius: 12,
      onTap: onTap,
      child: Opacity(
        // The reason a sound does not fit stays readable.
        opacity: onTap == null && off == null ? 0.4 : 1,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: chosen
                ? context.stagePalette.skyGround
                : context.stagePalette.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: chosen
                  ? context.stagePalette.sky
                  : context.stagePalette.tileEdge,
              width: 2,
            ),
            boxShadow: chosen
                ? [
                    BoxShadow(
                      color: context.stagePalette.skyGlow,
                      spreadRadius: 3,
                    ),
                  ]
                : null,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Opacity(
                opacity: off == null ? 1 : 0.4,
                child: SoundLine(
                  [name],
                  minSize: 18,
                  maxLines: 2,
                  style: TextStyle(
                    color: context.stagePalette.ink,
                    fontSize: 25,
                    fontWeight: FontWeight.w700,
                    height: 1.1,
                  ),
                ),
              ),
              SoundLine(
                effects,
                minSize: 16,
                style: TextStyle(
                  color: context.stagePalette.muted,
                  fontSize: 20,
                  height: 1.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The foot of a sound's sheet: Rename and Delete with Cancel, or, once a
/// place is tapped, what plays where with Cancel and Keep.
///
/// The left side changes as a morphing button's words do, the old out over
/// the first half and the new in over the second, while Keep opens out of
/// Cancel's right edge (160 ms). With reduced motion it changes at once.
class _PlaceFoot extends StatelessWidget {
  const new({
    required this.sound,
    required this.place,
    required this.playing,
    required this.onRename,
    required this.onDelete,
    required this.onCancel,
    required this.onKeep,
  });

  final String sound;

  /// The place tapped, or null.
  final FxDestination? place;

  /// Whether the sound can be heard there.
  final bool playing;

  final VoidCallback onRename;
  final VoidCallback onDelete;
  final VoidCallback onCancel;
  final VoidCallback? onKeep;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final place = this.place;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: place == null ? 0 : 1),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : _morph,
      builder: (context, whole, _) {
        final t = math.min<double>(whole / _morphMove, 1);
        final word = math.max<double>(
          (whole - _morphMove) / (1 - _morphMove),
          0,
        );
        final open = Curves.easeOut.transform(t);
        return Row(
          children: [
            Expanded(
              child: t < 0.5
                  ? Opacity(
                      opacity: 1 - 2 * t,
                      child: IgnorePointer(
                        ignoring: place != null,
                        child: Row(
                          spacing: 14,
                          children: [
                            SoundButton(
                              key: const Key('sound_sheet_rename'),
                              label: l10n.fxSoundRename,
                              onTap: onRename,
                            ),
                            SoundButton(
                              key: const Key('sound_sheet_delete'),
                              label: l10n.fxSoundDelete,
                              destructive: true,
                              onTap: onDelete,
                            ),
                          ],
                        ),
                      ),
                    )
                  : Opacity(
                      opacity: 2 * t - 1,
                      child: place == null
                          ? null
                          : _PlayingLine(
                              sound: sound,
                              place: place,
                              playing: playing,
                            ),
                    ),
            ),
            const SizedBox(width: 14),
            SoundButton(
              key: const Key('sound_sheet_cancel'),
              label: l10n.cancel,
              onTap: onCancel,
            ),
            if (t > 0) ...[
              SizedBox(width: 14 * open),
              ClipRRect(
                borderRadius: BorderRadius.circular(SoundButton.radius),
                child: Align(
                  widthFactor: open,
                  child: Opacity(
                    opacity: open,
                    child: SoundButton(
                      key: const Key('sound_sheet_keep'),
                      label: l10n.fxKeep,
                      labelOpacity: word,
                      primary: true,
                      onTap: place == null ? null : onKeep,
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// What the tapped place holds now: the sound playing there, or that Keep
/// puts it there when it cannot be heard yet.
class _PlayingLine extends StatelessWidget {
  const new({required this.sound, required this.place, required this.playing});

  final String sound;
  final FxDestination place;
  final bool playing;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final target = watchFxPanelName(context, place);
    // The sound's name is set bold wherever the sentence puts it.
    const mark = '\u0000';
    final sentence =
        (playing
                ? l10n.fxPlayingOn(mark, target)
                : l10n.setupSoundsKeepAdds(mark, target))
            .split(mark);
    return Row(
      spacing: 14,
      children: [
        if (playing)
          SizedBox.square(
            dimension: 14,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: context.stagePalette.sky,
                shape: BoxShape.circle,
              ),
            ),
          ),
        Expanded(
          child: AppText.rich(
            key: const Key('sound_sheet_status'),
            TextSpan(
              style: TextStyle(color: context.stagePalette.muted, fontSize: 26),
              children: [
                TextSpan(text: sentence.first),
                TextSpan(
                  text: sound,
                  style: TextStyle(
                    color: context.stagePalette.ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                TextSpan(text: sentence.last),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// A My sounds button, 64 high: outlined, white when [primary], its words
/// red when it is [destructive].
class SoundButton extends StatelessWidget {
  /// Creates a [SoundButton].
  const new({
    required this.label,
    required this.onTap,
    this.primary = false,
    this.destructive = false,
    this.labelOpacity = 1,
    super.key,
  });

  /// Its corners.
  static const double radius = 14;

  /// The button's words.
  final String label;

  /// What it does; null leaves it inert.
  final VoidCallback? onTap;

  /// The white button: what the page or the sheet is for.
  final bool primary;

  /// Whether it deletes.
  final bool destructive;

  /// How visible the words are; the button keeps their width at 0.
  final double labelOpacity;

  @override
  Widget build(BuildContext context) => StageTap(
    semanticLabel: label,
    borderRadius: radius,
    onTap: onTap,
    child: Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 30),
      decoration: BoxDecoration(
        color: primary ? context.stagePalette.ink : null,
        borderRadius: BorderRadius.circular(radius),
        border: primary
            ? null
            : Border.all(color: context.stagePalette.sheetEdge, width: 2),
      ),
      child: Center(
        widthFactor: 1,
        child: Opacity(
          opacity: labelOpacity,
          child: AppText(
            label,
            maxLines: 1,
            style: TextStyle(
              color: primary
                  ? context.stagePalette.ground
                  : destructive
                  ? context.surface.rec
                  : context.stagePalette.soft,
              fontSize: 24,
              fontWeight: primary ? FontWeight.w800 : FontWeight.w700,
            ),
          ),
        ),
      ),
    ),
  );
}
