import 'dart:async';
import 'dart:convert';

import 'package:companion/app/app_tab.dart';
import 'package:companion/app/app_version.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/testing.dart';
import 'package:document_store_client/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:songs_repository/songs_repository.dart';
import 'package:token_store_client/testing.dart';

import '../helpers/helpers.dart';

/// Types [code] with the keys of the page that asks for it.
Future<void> typeCode(WidgetTester tester, String code) async {
  for (final digit in code.split('')) {
    await tester.tap(find.widgetWithText(CompanionTap, digit));
    await tester.pump();
  }
  await tester.settle();
}

/// The whole app's repositories with a console that a test controls. It
/// answers at every address.
class TestConsole {
  /// With [isKnown] this device is paired with it. The app was on [tab] when it
  /// ended.
  new({bool isKnown = false, AppTab? tab}) {
    if (isKnown) {
      tokens.tokens[id] = 'token';
      documents.documents['consoles'] = jsonEncode({
        'consoles': [
          {'id': id, 'name': 'Segno', 'host': '192.168.1.20', 'port': 7346},
        ],
      });
    }
    if (tab != null) {
      documents.documents['songs'] = jsonEncode({
        'version': 1,
        'setName': '',
        'order': <String>[],
        'songs': <Object>[],
        'place': {'part': 0, 'page': tab.name},
      });
    }
  }

  /// Of the console that the app plays itself.
  static const String id = 'pretend';

  final TestLinkClient link = TestLinkClient();
  final FakeDiscoveryClient discovery = FakeDiscoveryClient();
  final TestTokenStore tokens = TestTokenStore();
  final FakeDocumentStore documents = FakeDocumentStore();
  final FakeScreenClient screen = FakeScreenClient();

  late final ConsoleRepository repository = ConsoleRepository(
    link: link,
    discovery: discovery,
    tokens: tokens,
    documents: documents,
    version: kAppVersion,
    language: () => 'en',
  );

  late final TestRepositories repositories = TestRepositories(
    console: repository,
    songs: SongsRepository(documents: documents),
    screen: ScreenRepository(screen: screen),
  );

  /// Ends the open link as a console does for [refusal], and keeps it so.
  Future<void> refuse(WidgetTester tester, ConsoleRefusal refusal) async {
    switch (refusal) {
      case ConsoleRefusal.forgotten:
        link.endLink(const LinkEnd(reason: ByeReason.forgotten));
      case ConsoleRefusal.consoleTooOld:
        link.endLink(const LinkEnd(reason: ByeReason.wrongVersion));
      case ConsoleRefusal.appTooOld:
        link.endLink(
          const LinkEnd(
            reason: ByeReason.wrongVersion,
            protocol: kCompanionProtocolVersion + 1,
          ),
        );
      case ConsoleRefusal.replaced:
        link.endLink(const LinkEnd(reason: ByeReason.replaced));
      case ConsoleRefusal.tooManyDevices:
        link
          ..openRefusal = const TooManyDevices()
          ..endLink();
      case ConsoleRefusal.turnedOff:
        link
          ..endLink(const LinkEnd(reason: ByeReason.turnedOff))
          ..silent = true;
      case ConsoleRefusal.misunderstood:
        link
          ..openRefusal = const BadReply()
          ..endLink();
      case ConsoleRefusal.unreadable:
        tokens.isBroken = true;
        link.endLink();
    }
    // It is tried again every 2 seconds, and 5 times, before it is given up.
    for (var second = 0; second < 15; second++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(repository.state.refusal, refusal);
  }

  /// Ends everything that still runs. A widget test calls it in its body.
  Future<void> close(WidgetTester tester) async {
    await repository.close();
    // The songs are written a moment after a change, and a message goes away.
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(seconds: 1));
  }
}

class TestTokenStore extends FakeTokenStore {
  /// Whether the system gives no token back.
  bool isBroken = false;

  @override
  Future<String?> read(String consoleId) async => isBroken
      ? throw const TokenStoreException()
      : await super.read(consoleId);
}

class TestLinkClient extends PretendConsoleLinkClient {
  /// What opening a link fails with, while it answers who it is.
  LinkException? openRefusal;

  /// What pairing fails with.
  LinkException? pairRefusal;

  /// What it was paired with.
  String? code;
  String? deviceName;

  /// Holds the answer to who it is back until it completes.
  Completer<void>? stall;

  /// Who it says it is.
  String? consoleId;

  /// The version that it says it speaks.
  int protocol = kCompanionProtocolVersion;

  @override
  Future<FromConsole<HelloReply>> hello(ConsoleAddress address) async {
    await stall?.future;
    final (:consoleId, :reply) = await super.hello(address);
    return (
      consoleId: this.consoleId ?? consoleId,
      reply: HelloReply(
        consoleName: 'Segno',
        pairing: reply.pairing,
        protocol: protocol,
      ),
    );
  }

  @override
  Future<FromConsole<PairAccepted>> pair(
    ConsoleAddress address, {
    required String code,
    required String deviceName,
    required String installId,
  }) async {
    if (pairRefusal case final refusal?) throw refusal;
    this.code = code;
    this.deviceName = deviceName;
    final (:consoleId, :reply) = await super.pair(
      address,
      code: code,
      deviceName: deviceName,
      installId: installId,
    );
    return (consoleId: this.consoleId ?? consoleId, reply: reply);
  }

  @override
  Future<ConsoleLink> open(
    ConsoleAccess access, {
    required ClientHello hello,
  }) async {
    if (openRefusal case final refusal?) throw refusal;
    return await super.open(access, hello: hello);
  }
}
