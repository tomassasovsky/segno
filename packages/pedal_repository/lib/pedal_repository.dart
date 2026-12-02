/// The pedal layer for the Segno console board: the state-frame model and the
/// binary link codec shared with the board's firmware as one contract, the
/// `PedalRepository` over a `PedalLink`, the UART link to the board, and the
/// link every build without a board runs on, and the CTRL jacks as a
/// `ControllerSource` (`ConsoleCtrlSource`). The link's operating-system
/// boundary is `uart_client`'s; the composition root constructs it through
/// `package:pedal_repository/system.dart`.
library;

export 'src/console_ctrl_source.dart';
export 'src/noop_pedal_link.dart';
export 'src/pedal_ambient_light.dart';
export 'src/pedal_button.dart';
export 'src/pedal_color.dart';
export 'src/pedal_ctrl.dart';
export 'src/pedal_event.dart';
export 'src/pedal_link.dart';
export 'src/pedal_link_codec.dart';
export 'src/pedal_link_message.dart';
export 'src/pedal_mode.dart';
export 'src/pedal_power.dart';
export 'src/pedal_repository.dart';
export 'src/pedal_state_frame.dart';
export 'src/uart_pedal_link.dart';
