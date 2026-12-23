import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/foot_fx_words.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/edit_panel/fx_chain_editor.dart'
    show fxBlockSub;
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/theme/theme.dart';

/// The FX foot mode on the stage (`FootFxStates`): each column says whether
/// its track's chain is on, lists the chain, and its card names what a press
/// does next. A pedal with no binding turns its track's chain on and off; one
/// bound elsewhere shows what it drives, and how that reads, over its card.
/// Clear shows only when bound; Rec/Play, Stop and Undo keep their looper
/// jobs, so their strip slots stay empty as in Tracks.
class FootFxView extends StatelessWidget {
  /// Creates a [FootFxView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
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
    final words = FootFxWords(l10n, context.watch<TracksCubit>().state.names);
    final clear = pedals[PedalButton.clear];
    final clearPress = words.press(clear);
    // The cards line up: a hold on one keeps its place under all four.
    final holds = PedalBindingKey.trackButtons.any(
      (button) => pedals[button].hold != null,
    );
    return FootStage(
      key: const Key('foot_fx_view'),
      body: FootColumns(
        children: [
          for (final button in PedalBindingKey.trackButtons)
            _FxColumn(
              key: ValueKey(pedals[button].channel),
              pedal: pedals[button],
              selected: controlState.cursor == pedals[button].channel,
              holdSpace: holds,
              words: words,
              contacts: contacts,
            ),
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.fx,
        contacts: contacts,
        pedals: {
          PedalButton.mode: FootPedal(
            button: PedalButton.mode,
            press: l10n.actionModeExit,
          ),
          if (clearPress != null)
            PedalButton.clear: FootPedal(
              button: PedalButton.clear,
              press: clearPress,
              state: words.state(clear.press!),
            ),
          PedalButton.bank: FootPedal(
            button: PedalButton.bank,
            press: controlState.activeBank == 0
                ? l10n.footMixerTracksPage(5, 8)
                : l10n.footMixerTracksPage(1, 4),
          ),
        },
      ),
    );
  }
}

class _FxColumn extends StatelessWidget {
  const new({
    required this.pedal,
    required this.selected,
    required this.holdSpace,
    required this.words,
    required this.contacts,
    super.key,
  });

  final FootFxPedal pedal;
  final bool selected;
  final bool holdSpace;
  final FootFxWords words;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final press = words.press(pedal);
    final hold = words.hold(pedal);
    return FootColumn(
      channel: pedal.channel!,
      mode: InteractionMode.fx,
      selected: selected,
      contacts: contacts,
      holdSpace: holdSpace,
      // On an empty chain a press has nothing to turn, but a hold bound to
      // something else still acts.
      pedal: press == null && hold == null
          ? FootPedal(
              button: pedal.button,
              press: '',
              kind: FootPedalKind.inert,
              enabled: false,
            )
          : FootPedal(button: pedal.button, press: press ?? '', hold: hold),
      body: FootPanel(
        // The board's 18, inside the panel's 2 px edge.
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) => _FxChain(
            pedal: pedal,
            words: words,
            height: constraints.maxHeight,
          ),
        ),
      ),
    );
  }
}

/// A column's chain in [height]: whether it is on, then its effects, as many
/// as fit whole and how many more there are. What the pedal drives follows
/// at the foot when none of that shows it.
class _FxChain extends StatelessWidget {
  const new({required this.pedal, required this.words, required this.height});

  final FootFxPedal pedal;
  final FootFxWords words;
  final double height;

  static const double _gap = 16;
  static const double _moreHeight = 34;

  /// How many of [count] effects fit in [room], the gap before each counted:
  /// all of them, or as many as leave room for the line that counts the rest.
  static int _fitting(int count, double room) {
    int rows(double room) =>
        math.max(0, room ~/ (_EffectRow.height + _gap)).clamp(0, count);
    final all = rows(room);
    return all == count ? count : rows(room - _moreHeight - _gap);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final effects = pedal.effects;
    final room = height - FootStateStrip.height;
    var shown = _fitting(effects.length, room);
    final press = pedal.press;
    final slot = press?.slot;
    // The chain's strip and the rows already show the column's own chain and
    // the effects listed in it.
    final elsewhere =
        press != null &&
        !pedal.isOwnChain(press) &&
        !(slot != null &&
            pedal.isOnOwnTrack(press) &&
            effects.take(shown).any((effect) => effect.slotId == slot.slotId));
    final state = elsewhere ? words.state(press) : null;
    if (state != null) {
      shown = _fitting(effects.length, room - _DrivenTarget.height - _gap);
    }
    final more = effects.length - shown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: _gap,
      children: [
        if (effects.isEmpty)
          FootSoft(
            l10n.footFxNoEffects,
            size: 26,
            colour: context.stagePalette.muted,
          )
        else
          FootStateStrip((
            words: pedal.chainOn ? l10n.footFxChainOn : l10n.footFxChainOff,
            on: pedal.chainOn,
          ), key: const Key('foot_fx_chain')),
        for (final (index, effect) in effects.take(shown).indexed)
          _EffectRow(
            key: ValueKey(effect.slotId ?? index),
            effect: effect,
            chainOn: pedal.chainOn,
          ),
        if (more > 0)
          SizedBox(
            height: _moreHeight,
            child: FootSoft(
              l10n.footFxMore(more),
              key: const Key('foot_fx_more'),
              size: 24,
              colour: context.stagePalette.muted,
              maxLines: 1,
            ),
          ),
        if (state != null) ...[
          const Spacer(),
          _DrivenTarget(
            place: pedal.isOnOwnTrack(press!) ? null : words.place(press),
            state: state,
          ),
        ],
      ],
    );
  }
}

/// What a column's pedal drives when the column's chain does not show it:
/// where it is, and whether it is on.
class _DrivenTarget extends StatelessWidget {
  const new({required this.place, required this.state});

  /// `Input 2`, or null on the column's own track.
  final String? place;
  final FootState state;

  static const double _placeHeight = 34;
  static const double _gap = 8;

  static const double height = _placeHeight + _gap + FootStateStrip.height;

  @override
  Widget build(BuildContext context) => SizedBox(
    key: const Key('foot_fx_driven'),
    height: height,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.end,
      spacing: _gap,
      children: [
        if (place case final place?)
          SizedBox(
            height: _placeHeight,
            child: FootSoft(
              place,
              size: 24,
              colour: context.stagePalette.muted,
              maxLines: 1,
            ),
          ),
        FootStateStrip(state),
      ],
    ),
  );
}

/// One effect in a column's chain: its pedal, its name and its first setting,
/// or Off. Grey while the effect or its chain is off.
class _EffectRow extends StatelessWidget {
  const new({required this.effect, required this.chainOn, super.key});

  final TrackEffect effect;
  final bool chainOn;

  /// The row's height, its pedal's.
  static const double height = 84;

  /// Drops every colour, by the luminance of each.
  static const ColorFilter _grey = ColorFilter.matrix(<double>[
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 1, 0, //
  ]);

  static const ColorFilter _asIs = ColorFilter.matrix(<double>[
    1, 0, 0, 0, 0, //
    0, 1, 0, 0, 0, //
    0, 0, 1, 0, 0, //
    0, 0, 0, 1, 0, //
  ]);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final on = effect.effectiveEnabled && chainOn;
    final art = fxEntryArt(effect, live: true, chainOn: chainOn);
    return AnimatedOpacity(
      opacity: on ? 1 : 0.4,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : footSwapDuration,
      curve: Curves.easeOut,
      child: SizedBox(
        height: height,
        child: Row(
          spacing: 16,
          children: [
            Container(
              width: 58,
              height: height,
              // The board's picture keeps this margin round the pedal.
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: art == null
                  ? const _NoArt()
                  : ColorFiltered(
                      colorFilter: on ? _asIs : _grey,
                      child: FxArtView(art: art, fallback: const _NoArt()),
                    ),
            ),
            Expanded(
              child: AppText(
                fxBlockName(l10n, effect),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 28,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: AppText(
                effect.effectiveEnabled
                    ? fxBlockSub(l10n, effect, chainOn: true)
                    : l10n.footFxOff,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontSize: 24,
                  height: 1.2,
                  color: context.stagePalette.muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The place of an effect with no pedal drawn for it (a plugin): a blank
/// pedal.
class _NoArt extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      width: 48,
      height: 76,
      decoration: BoxDecoration(
        color: context.stagePalette.tile,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: context.stagePalette.edge, width: 2),
      ),
    ),
  );
}
