import 'package:companion/app/app_version.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:share_client/testing.dart';
import 'package:songs_repository/songs_repository.dart';
import 'package:take_player_client/testing.dart';
import 'package:takes_repository/takes_repository.dart';
import 'package:token_store_client/testing.dart';

/// What the app gives its pages. A test hands over the repositories it is
/// about, mostly mocks. The others are real, over clients that touch neither
/// the device nor the network, and [console] is one the pretend console
/// answers.
class TestRepositories {
  new({
    ConsoleRepository? console,
    SongsRepository? songs,
    TakesRepository? takes,
    EditRepository? edits,
    ScreenRepository? screen,
  }) : console = console ?? pretendConsole(),
       songs = songs ?? SongsRepository(documents: FakeDocumentStore()),
       takes =
           takes ??
           TakesRepository(
             link: PretendConsoleLinkClient(),
             documents: FakeDocumentStore(),
             player: FakeTakePlayer(),
             sharing: FakeShareClient(),
           ),
       edits =
           edits ??
           EditRepository(
             documents: FakeDocumentStore(),
             player: FakeTakePlayer(),
           ),
       screen = screen ?? ScreenRepository(screen: FakeScreenClient());

  final ConsoleRepository console;
  final SongsRepository songs;
  final TakesRepository takes;
  final EditRepository edits;
  final ScreenRepository screen;
}

/// The app's console repository with the pretend console behind it. A test
/// links them with `connect(ConsoleAddress.pretend)`, and calls `close()` in
/// its body: a widget test fails when a timer is left.
ConsoleRepository pretendConsole() => ConsoleRepository(
  link: PretendConsoleLinkClient(),
  discovery: FakeDiscoveryClient(),
  tokens: FakeTokenStore(),
  documents: FakeDocumentStore(),
  version: kAppVersion,
  language: () => 'en',
);
