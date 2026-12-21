import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';

import '../helpers/ableton_presets.dart';
import '../helpers/instruments_harness.dart';
import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;
  late StreamController<List<DrivePresets>> drives;
  AbletonLibraryRepository? library;

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    drives = StreamController<List<DrivePresets>>();
  });

  tearDown(() async {
    await library?.dispose();
    library = null;
    // Closed only once listened: an unheard close never completes.
    if (drives.hasListener) await drives.close();
    await rig.dispose();
  });

  /// Lists [presets] (and the drive's), and waits until they are read.
  Future<void> listPresets(WidgetTester tester, List<FixturePreset> presets) =>
      tester.runAsync(() async {
        library = fixtureLibrary(
          rig.instruments.parametersOfDevice('Drift'),
          presets,
          drives: drives.stream,
        );
        drives.add([stageKit]);
        do {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        } while (library!.library.scanning);
      });

  void testPage(String description, Future<void> Function(WidgetTester) body) =>
      testWidgets(description, (tester) async {
        try {
          await body(tester);
        } finally {
          await unmount(tester);
        }
      });

  String text(WidgetTester tester, String key) => (tester.widget(
    find.descendant(of: find.byKey(Key(key)), matching: find.byType(RichText)),
  ) as RichText).text.toPlainText();

  Future<void> tap(WidgetTester tester, Finder finder) =>
      act(tester, () => tester.tap(finder));

  Future<void> tapKey(WidgetTester tester, String key) =>
      tap(tester, find.byKey(Key(key)));

  bool enabled(WidgetTester tester, String key) =>
      tester.widget<PanelButton>(find.byKey(Key(key))).onTap != null;

  String presetKey(String name, {String root = internalPresetsRoot}) =>
      'ableton_preset_'
      '${bassPresets.firstWhere((p) => p.name == name && p.root == root).path}';

  testPage('a build without presets shows no Ableton family', (tester) async {
    await pumpInstruments(tester, rig);
    await tapKey(tester, 'instruments_add');
    expect(find.byKey(const Key('instruments_family_ableton')), findsNothing);
  });

  testPage('device, folder, preset, and back by the breadcrumb', (
    tester,
  ) async {
    await listPresets(tester, penLibrary());
    await pumpInstruments(tester, rig, ableton: library);
    await tapKey(tester, 'instruments_add');
    await tapKey(tester, 'instruments_family_ableton');
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Choose a device',
    );
    expect(find.text('54 presets'), findsOneWidget);
    // Each device by the name Live shows (the rack's, last, further down).
    for (final name in ['Analog', 'Electric', 'Meld', 'Tension', 'Wavetable']) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    expect(find.byKey(const Key('instruments_listen')), findsOneWidget);
    expect(enabled(tester, 'instruments_listen'), isFalse);
    expect(enabled(tester, 'instruments_dialog_confirm'), isFalse);

    // An unsupported device still opens, so its presets can be browsed.
    await tester.scrollUntilVisible(
      find.byKey(const Key('ableton_device_InstrumentGroupDevice')),
      200,
      scrollable: find
          .ancestor(
            of: find.byKey(const Key('ableton_device_Drift')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pump();
    expect(find.text('InstrumentGroupDevice'), findsOneWidget);
    expect(find.text('This device is not supported yet'), findsOneWidget);
    await tapKey(tester, 'ableton_device_InstrumentGroupDevice');
    expect(find.text('Other presets'), findsOneWidget);
    await tapKey(tester, 'ableton_crumb_0');

    await tapKey(tester, 'ableton_device_Drift');
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Choose a folder',
    );
    expect(find.byKey(const Key('ableton_folder_Bass')), findsOneWidget);
    await tapKey(tester, 'ableton_folder_Bass');
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Choose a preset',
    );
    expect(find.text('Internal'), findsNWidgets(3));
    expect(find.text('USB · STAGE KIT'), findsNWidgets(3));
    await tap(tester, find.byKey(Key(presetKey('Glass Sub'))));
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Glass Sub · Internal',
    );
    expect(enabled(tester, 'instruments_dialog_confirm'), isTrue);

    await tapKey(tester, 'ableton_crumb_1');
    expect(find.byKey(const Key('ableton_folder_Keys')), findsOneWidget);
    await tapKey(tester, 'ableton_crumb_0');
    expect(find.byKey(const Key('ableton_device_Drift')), findsOneWidget);
    // A Segno family leaves the section.
    await tapKey(tester, 'instruments_family_keys');
    expect(
      text(tester, 'instruments_library_status'),
      'Segno sounds · Choose a sound to audition',
    );
  });

  testPage('a preset that cannot play says why; Listen and Add stay off', (
    tester,
  ) async {
    await listPresets(tester, penLibrary());
    await pumpInstruments(tester, rig, ableton: library);
    await tapKey(tester, 'instruments_add');
    await tapKey(tester, 'instruments_family_ableton');
    await tapKey(tester, 'ableton_device_Drift');
    await tapKey(tester, 'ableton_folder_Bass');
    expect(find.text('This preset could not be read'), findsOneWidget);
    await tap(
      tester,
      find.byKey(Key(presetKey('Rubber Low', root: stageKit.path))),
    );
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Rubber Low · This preset could not be read',
    );
    expect(enabled(tester, 'instruments_listen'), isFalse);
    expect(enabled(tester, 'instruments_dialog_confirm'), isFalse);
    await tap(tester, find.byKey(Key(presetKey('Low Stack'))));
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Low Stack · This device is not supported yet',
    );
    expect(enabled(tester, 'instruments_dialog_confirm'), isFalse);
  });

  testPage('no presets: where to put them, and Look again', (tester) async {
    var scans = 0;
    await tester.runAsync(() async {
      library = AbletonLibraryRepository(
        scan:
            (
              root, {
              required stopped,
              stopRequested,
              filesRead,
              wavetablesInto,
              samplesInto,
            }) async {
              scans++;
              return await fixtureScan(const [], const [])(
                root,
                stopped: stopped,
              );
            },
        internalRoot: () async => internalPresetsRoot,
        drives: const Stream.empty(),
        beginDriveRead: (_) => null,
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    await pumpInstruments(tester, rig, ableton: library);
    await tapKey(tester, 'instruments_add');
    await tapKey(tester, 'instruments_family_ableton');
    expect(find.text('No Ableton presets found'), findsOneWidget);
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · No presets found',
    );
    expect(scans, 1);
    await tapKey(tester, 'ableton_look_again');
    expect(scans, 2);
  });

  testPage('a Tension preset plays, and its card opens its editor', (
    tester,
  ) async {
    await listPresets(tester, penLibrary());
    await pumpInstruments(tester, rig, ableton: library);
    await tapKey(tester, 'instruments_add');
    await tapKey(tester, 'instruments_family_ableton');
    await tapKey(tester, 'ableton_device_StringStudio');
    await tap(tester, find.text('Other presets'));
    await tap(tester, find.text('Tension One'));
    expect(enabled(tester, 'instruments_listen'), isTrue);
    await tapKey(tester, 'instruments_dialog_confirm');
    final sound = rig.stored.instruments.single.sound as AbletonSound;
    expect(sound.device, 'StringStudio');
    expect(rig.instruments.plays(sound), isTrue);
    await tapKey(tester, 'instruments_edit_sound');
    await tapKey(tester, 'editor_tab_filter');
    expect(
      find.byKey(const Key('editor_control_FilterCutoffFrequency')),
      findsOneWidget,
    );
  });

  testPage('Listen plays the preset; Add instrument adds it with its name', (
    tester,
  ) async {
    await listPresets(tester, penLibrary());
    await pumpInstruments(tester, rig, ableton: library);
    await tapKey(tester, 'instruments_add');
    await tapKey(tester, 'instruments_family_ableton');
    await tapKey(tester, 'ableton_device_Drift');
    await tapKey(tester, 'ableton_folder_Bass');
    await tap(tester, find.byKey(Key(presetKey('Glass Sub'))));
    await tapKey(tester, 'instruments_listen');
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Auditioning Glass Sub',
    );
    expect(rig.instruments.newAuditionSlot, isNotNull);
    await tapKey(tester, 'instruments_dialog_confirm');
    expect(rig.stored.instruments.single.name, 'Glass Sub');
    expect(
      rig.stored.instruments.single.sound,
      driftSoundOf(rig.instruments.parametersOfDevice('Drift'), bassPresets[2]),
    );
    // The card: the preset's name, and Edit sound in place of the sliders.
    expect(
      find.descendant(
        of: find.byKey(const Key('instruments_sound')),
        matching: find.text('Glass Sub'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('instruments_edit_sound')), findsOneWidget);
    expect(find.byKey(const Key('instruments_param_0')), findsNothing);

    // Its sound button opens at the preset's folder, the preset picked.
    await tapKey(tester, 'instruments_sound');
    expect(
      text(tester, 'instruments_library_status'),
      'Ableton presets · Glass Sub · Internal',
    );
    expect(text(tester, 'ableton_crumb_2'), 'Bass');
  });
}
