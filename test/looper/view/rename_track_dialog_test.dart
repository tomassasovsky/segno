import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/rename_track_dialog.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';

/// Refuses every save the caller waits for while [full]. The ordinary writes
/// hold, as on the console.
class _FullStore extends FakeKeyValueStore {
  bool full = true;

  @override
  Future<void> save(Map<String, Object?> values) async {
    if (full) throw StateError('disk full');
    await super.save(values);
  }
}

void main() {
  setUpAll(loadBundledFonts);

  final sheet = find.byKey(const Key('console_rename_sheet'));
  final cancel = find.byKey(const Key('console_rename_cancel'));
  final error = find.byKey(const Key('console_rename_error'));

  Future<void> open(WidgetTester tester, TracksCubit cubit) async {
    await tester.pumpApp(
      Builder(
        builder: (context) => TextButton(
          onPressed: () => unawaited(
            showRenameTrackDialog(
              context: context,
              cubit: cubit,
              channel: 0,
              current: 'BASS',
            ),
          ),
          child: const Text('open'),
        ),
      ),
      largeText: true,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('on a full drive a rename says so, and Cancel leaves the old '
      'name (SEG-152)', (tester) async {
    final settings = SettingsRepository(store: _FullStore());
    await settings.saveTrackNames({0: 'VOX'});
    final cubit = TracksCubit(settings: settings);
    addTearDown(cubit.close);
    await open(tester, cubit);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(error, findsOneWidget);
    expect(find.text('Could not save this name. Try again.'), findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(cubit.state.given, {0: 'VOX'});
    expect(await settings.loadTrackNames(), {0: 'VOX'});
  });

  testWidgets('while a session operation holds the rename, Cancel drops it '
      '(SEG-152)', (tester) async {
    final settings = SettingsRepository(store: FakeKeyValueStore());
    final cubit = TracksCubit(settings: settings);
    addTearDown(cubit.close);
    final end = Completer<void>();
    cubit.holdRenames(end.future);
    await open(tester, cubit);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    end.complete();
    await tester.pumpAndSettle();
    expect(cubit.state.given, isEmpty);
    expect(await settings.loadTrackNames(), isNull);
  });

  testWidgets("another session's names close the sheet with no error "
      '(SEG-152)', (tester) async {
    final cubit = TracksCubit(
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    addTearDown(cubit.close);
    final end = Completer<void>();
    cubit.holdRenames(end.future);
    await open(tester, cubit);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await cubit.install({0: 'KEYS'});
    end.complete();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(cubit.state.given, {0: 'KEYS'});
  });

  testWidgets('a name that could not be saved keeps the sheet open saying so, '
      'and saves on the next try (SEG-152)', (tester) async {
    final store = _FullStore();
    final settings = SettingsRepository(store: store);
    final cubit = TracksCubit(settings: settings);
    addTearDown(cubit.close);
    await open(tester, cubit);
    final size = tester.getSize(sheet);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(error, findsOneWidget);
    expect(find.text('Could not save this name. Try again.'), findsOneWidget);
    expect(tester.getSize(sheet), size);
    expect(clippedTexts(tester, within: error), isEmpty);
    expect(await settings.loadTrackNames(), isNull);

    store.full = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(await settings.loadTrackNames(), {0: 'BASS'});
  });
}
