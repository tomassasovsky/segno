import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/edit_panel/edit_controls_view.dart';
import 'package:segno/looper/view/edit_panel/edit_mix_tabs.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/sound_harness.dart';

/// A tab of the edit panel in the live setup's place for a page.
class _TabPage extends SoundPage {
  const new(this.tab);

  final Widget tab;

  @override
  Widget build(BuildContext context) => Material(child: tab);
}

void main() {
  late LiveSound sound;

  Future<void> pump(WidgetTester tester, Widget tab) async {
    sound = LiveSound();
    await sound.pump(
      tester,
      tracks: [
        (inputs: [(0, <String>[])], shared: <String>[]),
      ],
      page: _TabPage(tab),
    );
  }

  Future<void> change(WidgetTester tester, LooperEvent event) async {
    sound.bloc.add(event);
    await sound.settle(tester);
  }

  Future<void> doubleTap(WidgetTester tester, int tile) async {
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byKey(ValueKey(('edit_tile', tile))));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await sound.settle(tester);
  }

  testWidgets("a double tap resets a track's level, pan and fade time", (
    tester,
  ) async {
    await pump(tester, const TrackMixTab(channel: 0));
    await change(tester, const LooperVolumeChanged(0, 0.4));
    await change(tester, const LooperTrackPanChanged(0, pan: 0.5));
    final fade = tester.element(find.byType(TrackMixTab)).read<FadeSettings>();
    await fade.setUnit(FadeUnit.seconds);
    await fade.setOverride(0, 9000);
    await sound.settle(tester);
    expect(find.text('9 s'), findsOneWidget);

    await doubleTap(tester, 0);
    expect(sound.bloc.state.tracks.first.volume, 1);
    await doubleTap(tester, 1);
    expect(sound.bloc.state.tracks.first.pan, 0);
    await doubleTap(tester, 2);
    expect(fade.live.overrides, isEmpty);
    expect(find.text('9 s'), findsNothing);
  });

  testWidgets('the Fade time tile switches between Loops and Seconds, and a '
      'touch on the choice leaves the time', (tester) async {
    await pump(tester, const TrackMixTab(channel: 0));
    final fade = tester.element(find.byType(TrackMixTab)).read<FadeSettings>();
    await fade.setOverride(0, 0.5);
    await sound.settle(tester);
    expect(find.text('0.5×'), findsOneWidget);
    await tester.tap(find.text('Seconds'));
    await sound.settle(tester);
    expect(find.text('4 s'), findsOneWidget);
    // Twice, as fast as a double tap that resets the tile.
    await tester.tap(find.text('Loops'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Loops'));
    await sound.settle(tester);
    expect(find.text('0.5×'), findsOneWidget);
    expect(fade.live.passOverrides, {0: 0.5});
  });

  testWidgets('the Fade time choice is as tall as the panel’s other choices, '
      'and a touch beside it is the tile’s', (tester) async {
    await pump(tester, const TrackMixTab(channel: 0));
    final fade = tester.element(find.byType(TrackMixTab)).read<FadeSettings>();
    final loops = tester.getRect(find.byKey(const ValueKey(FadeUnit.loops)));
    final seconds = tester.getRect(
      find.byKey(const ValueKey(FadeUnit.seconds)),
    );
    // Placement's, in a block's options.
    for (final segment in [loops, seconds]) {
      expect(segment.height, greaterThanOrEqualTo(44));
      expect(segment.width, greaterThanOrEqualTo(96));
    }

    // Beside, above and below it.
    for (final at in [
      loops.centerLeft - const Offset(12, 0),
      seconds.topCenter - const Offset(0, 12),
      seconds.bottomCenter + const Offset(0, 12),
    ]) {
      await tester.tapAt(at);
      await sound.settle(tester);
      expect(fade.live.unit, FadeUnit.loops);
      await tester.pump(const Duration(seconds: 1));
    }

    // A drag from the choice turns nothing, and one from the tile does.
    final before = fade.live;
    await tester.dragFrom(seconds.center, const Offset(-200, 0));
    await sound.settle(tester);
    expect(fade.live, before);
    await tester.dragFrom(
      loops.centerLeft - const Offset(12, 0),
      const Offset(200, 0),
    );
    await sound.settle(tester);
    expect(fade.live.unit, FadeUnit.loops);
    expect(fade.live.passOverrides[0], greaterThan(1));
  });

  testWidgets("a double tap resets an input's pan", (tester) async {
    await pump(tester, const InputMixTab(input: 0));
    await change(tester, const LooperInputPanChanged(0, pan: 0.5));
    expect(sound.bloc.state.inputSetup.panOf(0), 0.5);
    await doubleTap(tester, 0);
    expect(sound.bloc.state.inputSetup.panOf(0), 0);
  });

  testWidgets('Hear it live is both inputs’ of a stereo pair', (tester) async {
    await pump(tester, const InputMixTab(input: 0));
    final repository = sound.repository;
    expect(repository.setInputPair(input: 0, paired: true), EngineResult.ok);
    await sound.settle(tester);
    await tester.tap(find.text('Always'));
    await sound.settle(tester);
    expect(repository.monitorMode(0), MonitorMode.on);
    expect(repository.monitorMode(1), MonitorMode.on);
    expect(repository.monitorMode(2), MonitorMode.off);
  });

  testWidgets('with a ? bubble open, a turn or a push of the encoder only '
      'closes it (SEG-290)', (tester) async {
    await pump(tester, const InputMixTab(input: 0));
    final l10n = tester.element(find.byType(InputMixTab)).l10n;
    final bubble = find.byKey(const Key('explain_bubble'));
    void encoder(Intent intent) =>
        Actions.invoke(FocusManager.instance.primaryFocus!.context!, intent);
    double pan() => sound.bloc.state.inputSetup.panOf(0);

    for (final intent in const [
      StageEncoderTurnIntent(3),
      StageEncoderPressIntent(),
    ]) {
      final before = FocusManager.instance.primaryFocus;
      await tester.tap(find.byKey(Key('explain_${l10n.soundHearLive}')));
      await sound.settle(tester);
      expect(bubble, findsOneWidget);
      encoder(intent);
      await sound.settle(tester);
      expect(bubble, findsNothing);
      expect(pan(), 0);
      expect(FocusManager.instance.primaryFocus, before);
    }
    // The next turn is the panel's again.
    encoder(const StageEncoderTurnIntent(3));
    await sound.settle(tester);
    expect(pan(), isNot(0));
    expect(find.byType(EditControlsView), findsOneWidget);
  });

  testWidgets("a double tap resets an output's level and balance", (
    tester,
  ) async {
    await pump(tester, const OutputMixTab(bus: 0));
    await change(tester, const LooperOutputLevelChanged(0, level: 0.4));
    await change(tester, const LooperOutputBalanceChanged(0, balance: 0.5));
    await doubleTap(tester, 0);
    expect(sound.bloc.state.outputSetup.of(0).level, 1);
    await doubleTap(tester, 1);
    expect(sound.bloc.state.outputSetup.of(0).balance, 0);
  });

  testWidgets('a double tap on Mute only switches it twice', (tester) async {
    await pump(tester, const TrackMixTab(channel: 0));
    await change(tester, const LooperVolumeChanged(0, 0.4));
    await doubleTap(tester, 3);
    expect(sound.bloc.state.tracks.first.volume, 0.4);
    expect(sound.bloc.state.tracks.first.muted, isFalse);
  });
}
