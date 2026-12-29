import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/control/binding/foot_fx_words.dart';
import 'package:segno/control/binding/foot_mixer_words.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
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
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/theme/theme.dart';

/// The FX foot mode on the stage (`FootFxStates`): each column lists the one
/// chain its pedal reaches, that of its own track or input or the one the
/// pedal is bound to, and its card names what a press turns on and off and
/// says which it is. Bank pages, and its hold switches between Tracks and
/// Inputs, as in the Mixer.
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
    final inputNames = context.watch<InputsCubit>().state.names;
    final sources = context.select<LooperBloc, List<LiveSource>>(
      (bloc) => bloc.state.liveSources,
    );
    final words = FootFxWords(
      l10n,
      context.watch<TracksCubit>().state.names,
      inputName: (input) => l10n.inputName(inputNames, input, sources: sources),
    );
    final inputs = pedals.view.domain == FootMixerDomain.inputs;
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
          for (final (slot, button) in PedalBindingKey.trackButtons.indexed)
            _FxColumn(
              key: ValueKey((pedals.view.domain, pedals[button].channel, slot)),
              pedal: pedals[button],
              slot: slot,
              inputs: inputs,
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
              switched: words.switched(clear),
            ),
          PedalButton.bank: FootPedal(
            button: PedalButton.bank,
            press: footMixerNextPageWords(
              l10n,
              domain: pedals.view.domain,
              page: pedals.view.page,
              channelCount: pedals.channelCount,
              jackCount: pedals.jackCount,
            ),
            hold: footMixerOtherDomainWords(l10n, pedals.view.domain),
          ),
        },
      ),
    );
  }
}

class _FxColumn extends StatelessWidget {
  const new({
    required this.pedal,
    required this.slot,
    required this.inputs,
    required this.selected,
    required this.holdSpace,
    required this.words,
    required this.contacts,
    super.key,
  });

  final FootFxPedal pedal;

  /// The column's place, from the left.
  final int slot;

  /// Whether the columns show inputs.
  final bool inputs;
  final bool selected;
  final bool holdSpace;
  final FootFxWords words;
  final FootContacts contacts;

  /// What an Inputs column is called: its input, or what the player gave its
  /// pedal when that is not in the input's chain.
  String get _title {
    final press = pedal.press;
    if (pedal.role == FootFxRole.binding &&
        press != null &&
        !pedal.isInOwnChain(press)) {
      return words.switched(pedal).name;
    }
    return switch (pedal.input) {
      null => '',
      final input => words.inputName(input),
    };
  }

  @override
  Widget build(BuildContext context) {
    final press = words.press(pedal);
    final hold = words.hold(pedal);
    return FootColumn(
      channel: pedal.channel ?? slot,
      inputName: inputs ? _title : null,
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
          : FootPedal(
              button: pedal.button,
              press: press ?? '',
              hold: hold,
              switched: press == null ? null : words.switched(pedal),
            ),
      // Past the last input, and over one that cannot be worked on, there is
      // no chain to list, as the Mixer shows no level there.
      body: pedal.own == null && pedal.press == null
          ? const SizedBox.shrink()
          : FootPanel(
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

/// The chain a column's pedal reaches, in [height]: its name, then its
/// effects, as many as fit whole and how many more there are.
class _FxChain extends StatelessWidget {
  const new({required this.pedal, required this.words, required this.height});

  final FootFxPedal pedal;
  final FootFxWords words;
  final double height;

  static const double _gap = 16;
  static const double _lineHeight = 34;

  /// How many of [count] effects fit in [room], the gap before each counted:
  /// all of them, or as many as leave room for the line that counts the rest.
  static int _fitting(int count, double room) {
    int rows(double room) =>
        math.max(0, room ~/ (_EffectRow.height + _gap)).clamp(0, count);
    final all = rows(room);
    return all == count ? count : rows(room - _lineHeight - _gap);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final press = pedal.press;
    final address = press?.target?.address;
    if (press != null && (press.reading == null || address == null)) {
      return FootSoft(l10n.footFxUnavailable, size: 24);
    }
    if (press == null || address == null || pedal.emptyChain) {
      return const _Line(null);
    }
    // Read live, not from the binding's rig: a setting shows as it moves.
    final chains = press.target is FxChainTarget
        ? context.select<LooperBloc, List<FxAddress>>(
            (b) => fxChainsWith(b.state, address),
          )
        : [address];
    final effects = [
      for (final at in chains)
        for (final effect in watchFxChain(context, at))
          (effect: effect, on: watchFxChainOn(context, at)),
    ];
    final shown = _fitting(effects.length, height - _lineHeight);
    final more = effects.length - shown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: _gap,
      children: [
        _Line(words.chainName(pedal, press), key: const Key('foot_fx_chain')),
        if (effects.isEmpty) const _Line(null),
        for (final (index, (:effect, :on)) in effects.take(shown).indexed)
          _EffectRow(
            key: ValueKey(effect.slotId ?? index),
            effect: effect,
            chainOn: on,
          ),
        if (more > 0)
          _Line(l10n.footFxMore(more), key: const Key('foot_fx_more')),
      ],
    );
  }
}

/// One quiet line in a column's panel; null says there are no effects.
class _Line extends StatelessWidget {
  const new(this.text, {super.key});

  final String? text;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: _FxChain._lineHeight,
    child: FootSoft(
      text ?? context.l10n.footFxNoEffects,
      size: 24,
      colour: context.stagePalette.muted,
      maxLines: 1,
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
