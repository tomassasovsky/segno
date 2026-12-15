import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/interaction_mode.dart';

void main() {
  group('the session commands', () {
    Future<List<String>> labels(String locale) async {
      final l10n = await AppLocalizations.delegate.load(Locale(locale));
      return [
        for (final action in controlActionsIn(ControlActionGroup.sessions))
          controlActionLabel(l10n, const [], action),
      ];
    }

    test('are named as the accepted catalogue names them', () async {
      expect(await labels('en'), ['New session', 'Save session']);
    });

    test('are named in Spanish', () async {
      expect(await labels('es'), ['Nueva sesión', 'Guardar sesión']);
    });

    test('the Sessions face is named in both languages', () async {
      const action = ModeAction(InteractionMode.sessions);
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final es = await AppLocalizations.delegate.load(const Locale('es'));
      expect(controlActionLabel(en, const [], action), 'Sessions');
      expect(controlActionLabel(es, const [], action), 'Sesiones');
    });

    test('sit under the Sessions heading', () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        controlActionGroupLabel(l10n, ControlActionGroup.sessions),
        'Sessions',
      );
    });
  });

  group('instrument actions', () {
    const chord = InstrumentNoteAction(
      instrument: 'a',
      notes: [60, 64],
      hold: InstrumentHold.latch,
    );
    const sustain = InstrumentSustainAction(
      instrument: 'a',
      hold: InstrumentHold.held,
    );

    test('name the instrument, the notes and how long they last', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      const names = {'a': 'Electric keys'};
      expect(
        controlActionLabel(en, const [], chord, instruments: names),
        'Electric keys · C3 E3 · Latch',
      );
      expect(
        controlActionLabel(en, const [], sustain, instruments: names),
        'Electric keys · Sustain · While held',
      );
      expect(
        controlActionGroupLabel(en, ControlActionGroup.instruments),
        'Instruments',
      );
    });

    test('say when their instrument was removed', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        controlActionLabel(en, const [], chord),
        'Removed instrument · C3 E3 · Latch',
      );
    });
  });
}
