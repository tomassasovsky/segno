import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/notices/notices.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/helpers.dart';

/// Writes once [gate] lets it.
class _SlowStore extends FakeKeyValueStore {
  final Completer<void> gate = Completer();

  @override
  Future<void> setString(String key, String value) async {
    await gate.future;
    await super.setString(key, value);
  }
}

void main() {
  group('saveFxSound', () {
    testWidgets('asks again when a phone takes the name meanwhile', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(1920, 1080)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final store = _SlowStore();
      final presets = FxPresetsCubit(
        settings: SettingsRepository(store: store),
      );
      addTearDown(presets.close);
      final notices = NoticesCubit();
      addTearDown(notices.close);
      String? saved;
      await tester.pumpApp(
        BlocProvider.value(
          value: presets,
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () async => saved = await saveFxSound(
                context,
                entries: [BuiltInEffect(type: TrackEffectType.reverb)],
                suggested: 'Verse',
              ),
              child: const Text('save'),
            ),
          ),
        ),
        notices: notices,
      );
      final name = find.byKey(const Key('console_rename_sheet'));
      final replace = find.byKey(const Key('fx_replace_sound_replace'));

      // That of the phone is not written yet.
      unawaited(
        presets.save(
          name: 'Verse',
          entries: [BuiltInEffect(type: TrackEffectType.delay)],
        ),
      );
      await tester.tap(find.text('save'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(name, findsNothing);

      store.gate.complete();
      await tester.pumpAndSettle();
      expect(name, findsOneWidget);
      expect(saved, isNull);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.tap(replace);
      await tester.pumpAndSettle();

      expect(saved, 'Verse');
      final entry = presets.state.single.entries.single as BuiltInEffect;
      expect(entry.type, TrackEffectType.reverb);
    });
  });
}
