/// Keeps the link to the console and a mirror of its state.
library;

export 'package:console_link_client/console_link_client.dart'
    show
        BadReply,
        ConsoleAccess,
        ConsoleAddress,
        FromConsole,
        LinkException,
        NoConsole,
        PairingClosed,
        SlowDown,
        WrongCode;
export 'package:discovery_client/discovery_client.dart' show FoundConsole;
export 'package:token_store_client/token_store_client.dart'
    show TokenStoreException;

export 'src/another_console.dart';
export 'src/console_clock.dart';
export 'src/console_repository.dart';
export 'src/console_state.dart';
export 'src/control_hold.dart';
export 'src/link_delay.dart' show LinkDelay;
