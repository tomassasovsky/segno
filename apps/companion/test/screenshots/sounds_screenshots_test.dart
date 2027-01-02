@Tags(['screenshots'])
library;

import 'package:companion/app/app.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/common/dialog_scroll.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/sounds/board/sound_board.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion/sounds/dialogs/copy_pedal_dialog.dart';
import 'package:companion/sounds/dialogs/footswitch_row.dart';
import 'package:companion/sounds/dialogs/more_dialog.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

import '../connect/test_console.dart';
import '../helpers/helpers.dart';
import '../sounds/pump_sounds.dart';

const _all = [
  Size(1194, 834),
  Size(1500, 960),
  Size(1280, 800),
  Size(1024, 768),
  Size(768, 1024),
  Size(440, 956),
  Size(390, 844),
];
const _two = [Size(1194, 834), Size(390, 844)];

typedef _Act = Future<void> Function(WidgetTester tester, TestConsole console);

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  void shows(
    String name, {
    _Act? act,
    List<Size> sizes = _two,
    String? locale,
  }) {
    for (final size in sizes) {
      final at = '$name-${size.width.toInt()}x${size.height.toInt()}';
      testWidgets(at, (tester) async {
        tester.useScreen(size);
        // A test draws them without their blur.
        debugDisableShadows = false;
        if (locale != null) {
          tester.platformDispatcher.localesTestValue = [Locale(locale)];
          addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        }
        await tester.runAsync(
          () => FxStompTextures.instance.load(onError: (_, _) {}),
        );
        final console = TestConsole(isKnown: true, tab: AppTab.sounds);
        await tester.pumpAppThatPlays(console.repositories);
        await act?.call(tester, console);
        await tester.pumpASecond();
        await expectLater(
          find.byType(App),
          matchesGoldenFile('goldens/sounds-$at.png'),
        );
        debugDisableShadows = true;
        await console.close(tester);
      }, skip: !rendersScreenshots);
    }
  }

  SoundsCubit cubit(WidgetTester tester) =>
      tester.element(find.byType(SoundBoard)).read<SoundsCubit>();

  shows('input', sizes: _all);
  shows(
    'track',
    sizes: _all,
    act: (tester, _) async => cubit(tester).choose(const BoardPlace.track(0)),
  );

  shows(
    'all-tracks',
    sizes: _all,
    act: (tester, _) async =>
        cubit(tester).choose(const BoardPlace.allTracks()),
  );
  shows(
    'output',
    sizes: _all,
    act: (tester, _) async => cubit(tester).choose(const BoardPlace.output(0)),
  );
  for (final locale in ['en', 'es']) {
    for (final (name, spot) in const [
      ('all-tracks', BoardPlace.allTracks()),
      ('output', BoardPlace.output(0)),
    ]) {
      shows(
        '$name-speaker-$locale',
        sizes: const [Size(390, 844)],
        locale: locale,
        act: (tester, _) async {
          cubit(tester).choose(spot);
          await tester.pumpASecond();
          await tester.drag(find.byType(SoundBoard), const Offset(-1500, 0));
        },
      );
    }
  }
  shows(
    'output-pedals-mono',
    act: (tester, console) async {
      cubit(tester)
        ..choose(const BoardPlace.output(1))
        ..setMono(mono: true)
        ..switchMute();
      console.repository
          .send(const LoadSound(spot: 'output:1', sound: 'vocal-long-reverb'))
          .ignore();
    },
  );
  shows(
    'all-tracks-pedals',
    act: (tester, console) async {
      cubit(tester).choose(const BoardPlace.allTracks());
      for (final look in ['Compressor', 'Reverb']) {
        console.repository
            .send(AddPedal(chain: 'allTracks', index: 0, look: look))
            .ignore();
      }
    },
  );
  shows(
    'output-plays',
    act: (tester, _) async {
      cubit(tester).choose(const BoardPlace.output(0));
      await tester.pumpASecond();
      await tester.ensureVisible(find.byType(PlaysHereButton));
      await tester.pump();
      await tester.tap(find.byType(PlaysHereButton));
    },
  );

  /// Holds the first pedal of the first input and takes it to the second place.
  Future<TestGesture> move(WidgetTester tester) async {
    Finder at(int index) => find.byKey(
      ValueKey(('pedal', cubit(tester).state.cable.pedals[index].slot)),
    );
    final second = tester.getCenter(at(1));
    final finger = await tester.startGesture(tester.getCenter(at(0)));
    await tester.pump(const Duration(milliseconds: 350));
    await finger.moveTo(second - const Offset(30, 0));
    return finger;
  }

  shows(
    'moving',
    act: (tester, _) async {
      final finger = await move(tester);
      addTearDown(finger.up);
    },
  );
  shows(
    'moved',
    act: (tester, _) async {
      final finger = await move(tester);
      await tester.pumpASecond();
      await finger.up();
    },
  );
  shows(
    'plugin',
    act: (tester, console) async {
      cubit(tester).choose(const BoardPlace.track(0));
      console.repository
          .send(const LoadSound(spot: 'track:0', sound: 'mine-1'))
          .ignore();
    },
  );
  shows(
    'no-pedals',
    act: (tester, _) async => cubit(tester).choose(const BoardPlace.track(5)),
  );
  shows(
    'two-inputs',
    act: (tester, console) async {
      cubit(tester).choose(const BoardPlace.track(4));
      console.repository
          .send(const SetInputRecords(input: 1, channel: 4, on: true))
          .ignore();
    },
  );
  shows(
    'chosen-last',
    sizes: const [Size(390, 844)],
    act: (tester, _) async => cubit(tester).choose(const BoardPlace.track(6)),
  );
  shows(
    'muted-effects-off',
    act: (tester, _) async => cubit(tester)
      ..switchMute()
      ..switchEffects(),
  );
  shows(
    'speaker',
    sizes: const [Size(390, 844), Size(440, 956)],
    act: (tester, _) async {
      await tester.drag(find.byType(SoundBoard), const Offset(-1500, 0));
    },
  );
  shows('es', locale: 'es');

  Future<void> tap(WidgetTester tester, Finder button) async {
    await tester.pumpASecond();
    await tester.ensureVisible(button.first);
    await tester.tap(button.first);
    await tester.pumpASecond();
  }

  final l10n = lookupAppLocalizations(const Locale('en'));
  final allKnobs = find.text(l10n.soundsAllKnobs);
  final sound = find.byType(CompanionPill);

  shows(
    'knobs',
    sizes: _all,
    act: (tester, _) async {
      cubit(tester).choose(const BoardPlace.track(0));
      await tap(tester, allKnobs);
    },
  );
  shows(
    'knobs-reverb',
    act: (tester, _) async {
      cubit(tester).choose(const BoardPlace.input(0));
      await tester.pumpASecond();
      final reverb = cubit(tester).state.cable.pedals
          .firstWhere((pedal) => pedal.look == 'Reverb');
      await tap(
        tester,
        find.bySemanticsLabel(l10n.soundsEveryKnob(reverb.name)),
      );
    },
  );
  shows(
    'knobs-footswitch',
    sizes: const [Size(390, 844), Size(844, 390)],
    act: (tester, _) async {
      cubit(tester).choose(const BoardPlace.input(0));
      await tap(tester, allKnobs);
      final row = find.byType(FootswitchRow);
      await tester.scrollUntilVisible(
        row,
        200,
        scrollable: find
            .descendant(
              of: find.byType(DialogScroll),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpASecond();
    },
  );
  for (final locale in ['en', 'es']) {
    final words = lookupAppLocalizations(Locale(locale));

    /// Opens the knobs of the Delay of the first input, and scrolls to the
    /// buttons under them.
    Future<void> open(WidgetTester tester) async {
      cubit(tester).choose(const BoardPlace.input(0));
      await tester.pumpASecond();
      final delay = cubit(tester).state.cable.pedals
          .firstWhere((pedal) => pedal.look == 'Delay');
      await tap(
        tester,
        find.bySemanticsLabel(words.soundsEveryKnob(delay.name)),
      );
      await tester.scrollUntilVisible(
        find.text(words.soundsRemove),
        200,
        scrollable: find
            .descendant(
              of: find.byType(DialogScroll),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }

    shows(
      'knobs-actions-$locale',
      sizes: [..._all, const Size(844, 390)],
      locale: locale,
      act: (tester, _) => open(tester),
    );
    shows(
      'knobs-swap-$locale',
      locale: locale,
      act: (tester, _) async {
        await open(tester);
        await tap(tester, find.text(words.soundsSwap));
      },
    );
    shows(
      'knobs-copy-$locale',
      sizes: _all,
      locale: locale,
      act: (tester, _) async {
        await open(tester);
        await tap(tester, find.text(words.soundsCopyTo));
      },
    );
    shows(
      'knobs-copied-$locale',
      locale: locale,
      act: (tester, _) async {
        await open(tester);
        await tap(tester, find.text(words.soundsCopyTo));
        await tap(
          tester,
          find.descendant(
            of: find.byType(CopyPedalDialog),
            matching: find.text(words.soundsAllTracks),
          ),
        );
      },
    );
    shows(
      'knobs-reset-$locale',
      locale: locale,
      act: (tester, _) async {
        await open(tester);
        await tap(tester, find.text(words.soundsTimeOnBeat));
        await tap(tester, find.text(words.soundsReset));
      },
    );
  }
  shows(
    'knobs-plugin',
    act: (tester, console) async {
      cubit(tester).choose(const BoardPlace.track(0));
      console.repository
          .send(const LoadSound(spot: 'track:0', sound: 'mine-1'))
          .ignore();
      await tap(
        tester,
        find.bySemanticsLabel(l10n.soundsEveryKnob('Tape Machine')),
      );
    },
  );
  shows(
    'shelf',
    sizes: _all,
    act: (tester, _) => tap(tester, find.bySemanticsLabel(l10n.soundsAddPedal)),
  );
  shows(
    'sounds',
    sizes: _all,
    act: (tester, console) async {
      cubit(tester).choose(const BoardPlace.track(0));
      console.repository
          .send(const LoadSound(spot: 'track:0', sound: 'drums-gate'))
          .ignore();
      await tap(tester, sound);
    },
  );
  shows(
    'sounds-long-names',
    act: (tester, console) async {
      console.repository
          .send(const LoadSound(spot: 'input:0', sound: 'ed-s-keys'))
          .ignore();
      await tap(tester, sound);
    },
  );
  shows(
    'sounds-saved',
    act: (tester, console) async {
      for (final name in ['My vocal', 'Warm room']) {
        console.repository
            .send(SaveSound(spot: 'input:0', name: name))
            .ignore();
      }
      console.repository.send(const DeleteSound('mine-1')).ignore();
      console.repository
          .send(const LoadSound(spot: 'input:0', sound: 'mine-2'))
          .ignore();
      await tap(tester, sound);
    },
  );
  shows(
    'sounds-name',
    act: (tester, _) async {
      await tap(tester, sound);
      await tap(tester, find.text(l10n.soundsSave));
    },
  );
  shows(
    'sounds-replace',
    act: (tester, _) async {
      await tap(tester, sound);
      await tap(tester, find.text(l10n.soundsSave));
      await tester.enterText(find.byType(EditableText), 'Old tape');
      await tap(tester, find.text(l10n.save));
    },
  );
  shows(
    'sounds-deleted',
    act: (tester, console) async {
      console.repository
          .send(const LoadSound(spot: 'input:0', sound: 'mine-1'))
          .ignore();
      await tap(tester, sound);
      await tap(tester, find.text(l10n.soundsDelete));
    },
  );
  for (final (name, spot) in const [
    ('input', BoardPlace.input(0)),
    ('track', BoardPlace.track(3)),
    ('output', BoardPlace.output(0)),
  ]) {
    for (final locale in ['en', 'es']) {
      shows(
        'more-$name-$locale',
        sizes: locale == 'en' ? _all : _two,
        locale: locale,
        act: (tester, _) async {
          cubit(tester).choose(spot);
          await tap(tester, find.byType(MoreButton));
        },
      );
    }
  }
  shows('sounds-es', locale: 'es', act: (tester, _) => tap(tester, sound));
}
