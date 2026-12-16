import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/l10n/gen/app_localizations_es.dart';

import '../helpers/instruments_rig.dart';

/// The devices with an editor, and the settings each keeps as stored and does
/// not show.
const Map<String, Set<String>> _devices = {
  'Drift': {},
  'LoungeLizard': {'PerNotePitchBendRange'},
};

void main() {
  late InstrumentsRig rig;

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
  });

  tearDown(() => rig.dispose());

  for (final MapEntry(key: device, value: notShown) in _devices.entries) {
    group(device, () {
      test('every setting has one control, or is listed as not shown', () {
        final layout = deviceEditorLayoutOf(device)!;
        final placed = [
          for (final tab in layout.tabs)
            for (final row in tab.rows)
              for (final control in row.controls) control.parameter,
        ];
        expect(placed.toSet(), hasLength(placed.length));
        expect(
          {...placed, ...notShown},
          {for (final p in rig.instruments.parametersOfDevice(device)) p.name},
        );
        expect(placed.toSet().intersection(notShown), isEmpty);
      });

      test('a choice names every value the setting takes', () {
        final layout = deviceEditorLayoutOf(device)!;
        for (final p in rig.instruments.parametersOfDevice(device)) {
          final control = layout.controls[p.name];
          if (control == null) continue;
          final names = control.options(AppLocalizationsEn());
          final choice =
              control.kind == EditorControlKind.picker ||
              control.kind == EditorControlKind.selector;
          expect(
            names,
            hasLength(choice ? p.max.round() - p.min.round() + 1 : 0),
            reason: p.name,
          );
          expect(names.toSet(), hasLength(names.length), reason: p.name);
          if (control.kind == EditorControlKind.check) {
            expect(p.kind, AbletonParameterKind.toggle, reason: p.name);
          }
        }
      });

      test('no two controls of a row share a column', () {
        for (final tab in deviceEditorLayoutOf(device)!.tabs) {
          for (final row in tab.rows) {
            final taken = <(int, int?)>{};
            for (final c in row.controls) {
              for (var i = 0; i < c.span; i++) {
                expect(c.column + i, lessThan(5), reason: c.parameter);
                expect(
                  taken.add((c.column + i, c.shownWhen?.value)),
                  isTrue,
                  reason: c.parameter,
                );
              }
            }
          }
        }
      });

      for (final l10n in [AppLocalizationsEn(), AppLocalizationsEs()]) {
        test('every name is translated (${l10n.localeName})', () {
          for (final tab in deviceEditorLayoutOf(device)!.tabs) {
            expect(
              l10n.deviceEditorTab(tab.name),
              isNot(l10n.deviceEditorTab('-')),
              reason: tab.name,
            );
            for (final row in tab.rows) {
              expect(
                l10n.deviceEditorRow(row.label),
                isNot(l10n.deviceEditorRow('-')),
                reason: row.label,
              );
              for (final control in row.controls) {
                expect(
                  l10n.deviceEditorControl(control.label),
                  isNot(l10n.deviceEditorControl('-')),
                  reason: control.label,
                );
                expect(
                  control.options(l10n),
                  isNot(contains(l10n.deviceEditorOption('-'))),
                  reason: control.parameter,
                );
              }
            }
          }
        });
      }
    });
  }

  test('a device with no editor has no layout', () {
    expect(deviceEditorLayoutOf('StringStudio'), isNull);
    expect(deviceEditorLayoutOf('Nope'), isNull);
  });

  test('settings read in the units a player knows', () {
    expect(editorReadout(EditorUnit.semitonesFrom12, 12), '0 st');
    expect(editorReadout(EditorUnit.semitonesFrom12, 24), '+12 st');
    expect(editorReadout(EditorUnit.semitonesFrom12, 0), '-12 st');
    expect(editorReadout(EditorUnit.octavesInSemitones, 1 / 6), '2.0 st');
    expect(editorReadout(EditorUnit.octavesInSemitones, 1), '12.0 st');
    expect(editorReadout(EditorUnit.centsFromMiddle, 0.5), '0 ct');
    expect(editorReadout(EditorUnit.centsFromMiddle, 1), '+50 ct');
    expect(editorReadout(EditorUnit.percentFromMiddle, 0), '-100%');
    expect(editorReadout(EditorUnit.percentFromMiddle, 0.5), '0%');
  });
}
