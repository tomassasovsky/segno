/// Keeps the takes on this device.
library;

export 'package:console_link_client/console_link_client.dart'
    show ConsoleAccess, ConsoleAddress;
export 'package:share_client/share_client.dart' show ShareException;
export 'package:take_player_client/take_player_client.dart'
    show TakePlayerException;

export 'src/known_pedals.dart';
export 'src/local_take.dart';
export 'src/pedals_refused_exception.dart';
export 'src/remade_progress.dart';
export 'src/remade_sounds.dart' show RemadeFetch;
export 'src/take_download.dart';
export 'src/takes_repository.dart';
