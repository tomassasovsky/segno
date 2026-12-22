@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/options_sheet.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/shortcuts_help_sheet.dart';
import 'package:segno/performance/view/connect_usb_sheet.dart';
import 'package:segno/system/view/console_licences_sheet.dart';

import '../helpers/helpers.dart';

/// Images of the app's popups on the redesign's sheet (SEG-244) for review,
/// in both languages. CI renders them into the `screenshots` artifact;
/// nothing compares pixels.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  Future<void> shoot(
    WidgetTester tester,
    String name,
    void Function(BuildContext context) open, {
    Locale? locale,
  }) async {
    WidgetsApp.debugAllowBannerOverride = false;
    addTearDown(() => WidgetsApp.debugAllowBannerOverride = true);
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => open(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
      locale: locale,
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(Navigator).first,
      matchesGoldenFile('goldens/popup_$name.png'),
    );
  }

  for (final (locale, suffix) in const [
    (Locale('en'), ''),
    (Locale('es'), '_es'),
  ]) {
    testWidgets('delete a session $suffix', (tester) async {
      await shoot(tester, 'delete$suffix', locale: locale, (context) {
        final l10n = context.l10n;
        unawaited(
          showConfirmSheet(
            context,
            title: l10n.sessionDeleteConfirmTitle('Evening loop'),
            body: l10n.sessionDeleteConfirmBody,
            confirmLabel: l10n.sessionDelete,
            destructive: true,
          ),
        );
      });
    }, skip: !rendersScreenshots);

    testWidgets('connect a USB drive $suffix', (tester) async {
      await shoot(
        tester,
        'connect_usb$suffix',
        locale: locale,
        (context) => unawaited(
          showSystemSheet<void>(
            context,
            builder: (_) => ConnectUsbSheet(onTryAgain: () {}),
          ),
        ),
      );
    }, skip: !rendersScreenshots);

    testWidgets('a sound of that name is there $suffix', (tester) async {
      await shoot(
        tester,
        'replace_sound$suffix',
        locale: locale,
        (context) => unawaited(
          showSystemSheet<bool>(
            context,
            overStage: true,
            builder: (_) => const FxReplaceSoundSheet(name: 'Dub echo'),
          ),
        ),
      );
    }, skip: !rendersScreenshots);

    testWidgets('keyboard shortcuts $suffix', (tester) async {
      await shoot(
        tester,
        'shortcuts$suffix',
        locale: locale,
        (context) => unawaited(showShortcutsHelp(context)),
      );
    }, skip: !rendersScreenshots);

    testWidgets('More $suffix', (tester) async {
      await shoot(tester, 'more$suffix', locale: locale, (context) {
        final l10n = context.l10n;
        unawaited(
          showOptionsSheet(
            context,
            title: 'Evening loop',
            options: [
              SheetOption(id: 'a', label: l10n.sessionSave),
              SheetOption(id: 'b', label: l10n.sessionSaveAs),
              SheetOption(id: 'c', label: l10n.libraryMoveToFolder),
              SheetOption(id: 'd', label: l10n.libraryHideFromPedal),
              SheetOption(id: 'e', label: l10n.libraryBackUp),
              SheetOption(id: 'f', label: l10n.libraryBackupsOpen),
            ],
          ),
        );
      });
    }, skip: !rendersScreenshots);
  }

  testWidgets('a folder list longer than the sheet', (tester) async {
    await shoot(tester, 'move_to_folder', (context) {
      final l10n = context.l10n;
      unawaited(
        showOptionsSheet(
          context,
          title: l10n.libraryMoveTitle,
          name: 'Evening loop',
          options: [
            SheetOption(
              id: 'none',
              label: l10n.libraryFolderUnfiled,
              enabled: false,
            ),
            for (var i = 1; i <= 12; i++)
              SheetOption(id: '$i', label: 'Folder $i'),
          ],
        ),
      );
    });
  }, skip: !rendersScreenshots);

  testWidgets('open-source notices', (tester) async {
    LicenseRegistry.reset();
    LicenseRegistry.addLicense(
      () => Stream.fromIterable([
        for (var i = 0; i < 60; i++)
          LicenseEntryWithLineBreaks(
            ['package_${i.toString().padLeft(2, '0')}'],
            'Redistribution and use in source and binary forms, with or '
            'without modification, are permitted.\n\nNo warranty.',
          ),
      ]),
    );
    await shoot(
      tester,
      'licences',
      (context) => unawaited(
        showConsoleLicences(context, packages: readConsoleLicencePackages()),
      ),
    );
  }, skip: !rendersScreenshots);
}
