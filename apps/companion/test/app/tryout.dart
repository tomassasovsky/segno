import 'dart:io';

import 'package:companion/app/app_version.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_client/testing.dart';
import 'package:songs_repository/songs_repository.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';
import 'package:token_store_client/testing.dart';

import '../helpers/helpers.dart';

/// The app as it is on a device that just got it, tried without a console. All
/// of it is real but the player and the device itself. Its files are on the
/// disk.
class Tryout {
  new() : _folder = Directory.systemTemp.createTempSync('tryout') {
    addTearDown(() => _folder.deleteSync(recursive: true));
  }

  final Directory _folder;

  /// The time of the console and of the app, in µs.
  int now = 0;

  late final FakeDocumentStore documents = FakeDocumentStore(
    root: _folder.path,
  );
  late final PretendConsoleLinkClient link = PretendConsoleLinkClient(
    now: () => now,
  );
  final FakeTakePlayer player = _Player();

  late final TestRepositories repositories = TestRepositories(
    console: ConsoleRepository(
      link: link,
      discovery: FakeDiscoveryClient(),
      tokens: FakeTokenStore(),
      documents: documents,
      version: kAppVersion,
      language: () => 'en',
      now: () => now,
    ),
    songs: SongsRepository(documents: documents),
    takes: TakesRepository(
      link: link,
      documents: documents,
      player: player,
      sharing: FakeShareClient(),
    ),
    edits: EditRepository(documents: documents, player: player),
  );

  static final AppLocalizations l10n = lookupAppLocalizations(
    const Locale('en'),
  );

  /// The name of the newest take of the console.
  String get newestTake =>
      repositories.console.value<TakesInfo>(StateKeys.takes)!.items.first.name;

  /// Opens the app and plays without a console.
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWholeApp(repositories: repositories);
    await tester.tap(find.text(l10n.connectTry));
    await go(tester);
  }

  /// Lets the time of the app and of the console go on together.
  Future<void> go(WidgetTester tester, [int frames = 40]) async {
    for (var frame = 0; frame < frames; frame++) {
      now += 16000;
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  /// Waits for real files until [found] shows. A download takes some 350 turns,
  /// and more on a busy machine, so only a hang gets to the end.
  Future<void> waitFor(WidgetTester tester, Finder found) async {
    for (var i = 0; i < 4000 && found.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await go(tester, 1);
    }
    expect(found, findsWidgets);
  }

  /// Ends everything that still runs.
  Future<void> close(WidgetTester tester) async {
    await repositories.console.close();
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(seconds: 1));
  }
}

/// Opens whatever file is there.
class _Player extends FakeTakePlayer {
  @override
  Future<PlayerSource> load(String path) async => File(path).existsSync()
      ? PlayerSource(path: path, length: const Duration(seconds: 21))
      : throw TakePlayerException(path);
}
