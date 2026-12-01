/// The UART client for the composition root.
///
/// Kept apart from `pedal_repository.dart`, so the app constructs the native
/// serial client in one place and nothing else in it reaches `uart_client`.
library;

export 'package:uart_client/uart_client.dart' show NativeUartPedalIo, UartPort;
