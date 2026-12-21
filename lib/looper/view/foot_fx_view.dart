import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/theme/theme.dart';

/// The FX foot mode on the stage (`STAGE / FX foot mode`): each column lists
/// its track's chain and says what its track pedal is bound to; the card
/// names what a press drives. A pedal with no binding turns its track's
/// chain on and off. Clear shows only when bound; Rec/Play, Stop and Undo
/// keep their looper jobs, so their strip slots stay empty as in Tracks.
class FootFxView extends StatelessWidget {
  /// Creates a [FootFxView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final controlState = context.watch<ControlCubit>().state;
    // An Equatable projection, so meter and playhead ticks do not redraw it.
    final pedals = context.select<LooperBloc, FootFxProjection>(
      (bloc) => projectFootFx(
        controlState,
        bloc.state,
        chainAt: controlState.rig.chainEntriesAt,
      ),
    );
    final control = context.read<ControlCubit>();
    final contacts = FootContacts(
      pressed: control.footFxPressed,
      released: control.footFxReleased,
      cancelled: control.footFxCancelled,
      activate: control.activateFootFxPedal,
    );
    final words = _FxWords(
      context.l10n,
      context.watch<TracksCubit>().state.names,
    );
    const mode = InteractionMode.fx;
    return FootStage(
      key: const Key('foot_fx_view'),
      body: FootColumns(
        children: [
          for (final button in PedalBindingKey.trackButtons)
            _FxColumn(
              key: ValueKey(
                controlState.bankBaseChannel +
                    button.index -
                    PedalButton.track1.index,
              ),
              pedal: pedals[button],
              channel:
                  controlState.bankBaseChannel +
                  button.index -
                  PedalButton.track1.index,
              selected:
                  controlState.cursor ==
                  controlState.bankBaseChannel +
                      button.index -
                      PedalButton.track1.index,
              words: words,
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(
        mode: mode,
        contacts: contacts,
        pedals: {
          for (final button in const [
            PedalButton.recPlay,
            PedalButton.stop,
            PedalButton.undo,
            PedalButton.clear,
          ])
            button: words.pedal(pedals[button]),
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: context.l10n.actionModeExit,
          ),
        },
      ),
    );
  }
}

class _FxColumn extends StatelessWidget {
  const new({
    required this.pedal,
    required this.channel,
    required this.selected,
    required this.words,
    required this.contacts,
    super.key,
  });

  final FootFxPedal pedal;
  final int channel;
  final bool selected;
  final _FxWords words;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final effects = context.select<LooperBloc, List<TrackEffect>>(
      (bloc) =>
          bloc.state.tracks
              .where((track) => track.channel == channel)
              .firstOrNull
              ?.effects ??
          const [],
    );
    final binding = pedal.binding;
    final String note;
    if (pedal.role == FootFxRole.binding) {
      final target = pedal.target;
      final name = words.targetName(pedal);
      note = pedal.stale || target == null
          ? l10n.footFxTargetMissing
          : target is FxRackTarget
          ? l10n.footFxBoundRack(name)
          : binding!.behavior == BindingBehavior.momentary
          ? l10n.footFxBoundHeld(name)
          : l10n.footFxBoundToggle(name);
    } else if (effects.isEmpty) {
      note = l10n.footFxNoEffects;
    } else {
      note = l10n.footFxNotBound;
    }
    return FootColumn(
      channel: channel,
      mode: InteractionMode.fx,
      selected: selected,
      contacts: contacts,
      pedal: words.pedal(pedal),
      body: FootPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 10,
          children: [
            FootSoft(l10n.footFxChain, size: 16, colour: StagePalette.faint),
            // The FootFx board lists at most three effects. A longer chain
            // shows two and how many more it holds.
            for (final effect
                in effects.length > footFxRows
                    ? effects.take(footFxRows - 1)
                    : effects)
              _EffectRow(
                name: fxBlockName(l10n, effect),
                on: effect.effectiveEnabled,
              ),
            if (effects.length > footFxRows)
              FootSoft(
                l10n.footFxMore(effects.length - footFxRows + 1),
                key: const Key('foot_fx_more'),
                size: 20,
                maxLines: 1,
              ),
            Flexible(child: FootSoft(note, size: 20, maxLines: 3)),
          ],
        ),
      ),
    );
  }
}

/// The most chain lines an FX column lists, as the FootFx board draws.
const footFxRows = 3;

/// One effect in a column's chain: a dot, its name, and Off when it is off.
class _EffectRow extends StatelessWidget {
  const new({required this.name, required this.on});

  final String name;
  final bool on;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    spacing: 12,
    children: [
      Transform.translate(
        offset: const Offset(0, -3),
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: on ? StagePalette.soft : StagePalette.tileOn,
            shape: BoxShape.circle,
          ),
        ),
      ),
      Expanded(
        child: AppText(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w500,
            color: on ? StagePalette.ink : StagePalette.faint,
          ),
        ),
      ),
      if (!on)
        AppText(
          context.l10n.footFxOff,
          style: const TextStyle(fontSize: 18, color: StagePalette.dim),
        ),
    ],
  );
}

/// The words a pedal's card and its column's note use.
class _FxWords {
  const new(this.l10n, this.trackNames);

  final AppLocalizations l10n;
  final List<String> trackNames;

  /// What [pedal] drives, by name.
  String targetName(FootFxPedal pedal) {
    final target = pedal.target;
    if (pedal.stale || target == null) return l10n.footFxTargetMissing;
    return _fxTargetName(l10n, target, pedal.targetEntries) ??
        bindingTargetLabel(l10n, trackNames, target);
  }

  /// [pedal] as a card or strip cell: lit when bound or when it turns its
  /// track's chain; nothing for a pedal with nothing behind it.
  FootPedal pedal(FootFxPedal pedal) {
    final button = pedal.button;
    switch (pedal.role) {
      case FootFxRole.binding:
        final hold = pedal.binding!.decodeHoldTarget();
        return FootPedal(
          button: button,
          press: targetName(pedal),
          hold: hold == null
              ? null
              : _fxTargetName(l10n, hold, pedal.holdEntries) ??
                    bindingTargetLabel(l10n, trackNames, hold),
        );
      case FootFxRole.trackChain when pedal.effects.isNotEmpty:
        final name = l10n.trackName(trackNames, pedal.channel!);
        return FootPedal(
          button: button,
          press: pedal.lit
              ? l10n.footFxChainOff(name)
              : l10n.footFxChainOn(name),
        );
      // Rec/Play, Stop and Undo keep their looper jobs, as in Tracks.
      case FootFxRole.looper:
        return FootPedal(
          button: button,
          press: switch (button) {
            PedalButton.recPlay => l10n.actionRecordPlay,
            PedalButton.stop => l10n.actionStop,
            _ => l10n.actionUndo,
          },
          hold: button == PedalButton.undo ? l10n.actionRedo : null,
          kind: FootPedalKind.same,
        );
      case FootFxRole.trackChain ||
          FootFxRole.inert ||
          FootFxRole.bank ||
          FootFxRole.exit:
        return FootPedal(
          button: button,
          press: '',
          kind: FootPedalKind.inert,
          enabled: false,
        );
    }
  }
}

/// What a chain is called (racks by name: `Funk Wah`): the rack's name when
/// every entry belongs to one rack, the effect's name for a single
/// standalone effect, and null when the chain is empty or spans several
/// racks.
String? _chainName(AppLocalizations l10n, List<TrackEffect> entries) {
  if (entries.isEmpty) return null;
  if (fxSoleRack(entries) case final rack?) return rack.name;
  if (entries.length == 1) return fxBlockName(l10n, entries.single);
  return null;
}

/// The name of what [target] drives: the chain's rack or effect for a chain
/// target, the rack a rack target names, the one effect a slot target names;
/// null when [entries] (the chain the target reaches) is empty or gone, when
/// a chain target's chain spans several racks, or when the named rack or
/// effect is gone.
String? _fxTargetName(
  AppLocalizations l10n,
  FxBindingTarget target,
  List<TrackEffect>? entries,
) {
  if (entries == null || entries.isEmpty) return null;
  return switch (target) {
    FxChainTarget() => _chainName(l10n, entries),
    FxSlotTarget(:final slotId) => switch (entries.where(
      (entry) => entry.slotId == slotId,
    )) {
      final matches when matches.isNotEmpty => fxBlockName(l10n, matches.first),
      _ => null,
    },
    FxRackTarget(:final rackId) => fxSoleRack([
      for (final entry in entries)
        if (entry.rack?.id == rackId) entry,
    ])?.name,
  };
}
