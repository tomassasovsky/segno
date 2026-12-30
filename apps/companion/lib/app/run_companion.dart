import 'dart:async';
import 'dart:developer';

import 'package:companion/app/app.dart';
import 'package:companion/app/app_version.dart';
import 'package:companion/app/font_licenses.dart';
import 'package:companion/bootstrap.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:console_repository/console_repository.dart';
import 'package:discovery_client/discovery_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/widgets.dart';
import 'package:pedal_art/pedal_art.dart';
import 'package:screen_client/screen_client.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:share_client/share_client.dart';
import 'package:songs_repository/songs_repository.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:takes_repository/takes_repository.dart';
import 'package:token_store_client/token_store_client.dart';

/// Starts the app, whatever its flavor. The one place that makes data clients.
Future<void> runCompanion() => bootstrap(() {
  registerFontLicenses();

  // A pedal that is drawn before they are there is plain, and gets its texture
  // when they are.
  unawaited(
    FxStompTextures.instance.load(
      onError: (asset, error) => log('$asset did not load: $error'),
    ),
  );

  // One client for every console, the pretend one too: nobody else chooses.
  final link = RoutingConsoleLinkClient(
    socket: SocketConsoleLinkClient(),
    pretend: PretendConsoleLinkClient(),
  );
  final documents = FileDocumentStore();
  final player = SoLoudTakePlayer();

  return App(
    console: ConsoleRepository(
      link: link,
      discovery: BonsoirDiscoveryClient(),
      tokens: SecureTokenStore(),
      documents: documents,
      version: kAppVersion,
      language: _language,
    ),
    songs: SongsRepository(documents: documents),
    takes: TakesRepository(
      link: link,
      documents: documents,
      player: player,
      sharing: SystemShareClient(),
    ),
    edits: EditRepository(documents: documents, player: player),
    screen: ScreenRepository(screen: WakelockScreenClient()),
  );
});

/// The language that the app shows on this device now.
String _language() => basicLocaleListResolution(
  WidgetsBinding.instance.platformDispatcher.locales,
  AppLocalizations.supportedLocales,
).languageCode;
