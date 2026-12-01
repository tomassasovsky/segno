/// Data client for systemd's service notification socket.
///
/// `systemdNotifyFromEnvironment` returns how this process tells systemd it
/// is ready and how it is, or null when systemd is not listening.
/// `UnixDatagramNotifier` speaks the protocol itself, with libc over
/// `dart:ffi`.
library;

export 'src/systemd_notify.dart'
    show SystemdNotify, UnixDatagramNotifier, systemdNotifyFromEnvironment;
