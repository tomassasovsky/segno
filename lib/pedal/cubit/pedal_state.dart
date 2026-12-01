part of 'pedal_cubit.dart';

/// Link status, raw physical readings and the canonical LED frame.
class PedalState extends Equatable {
  const new({
    this.status = PedalLinkStatus.disconnected,
    this.firmwareVersion,
    this.protocolVersion,
    this.frame,
    this.ctrl = const {},
    this.powerSupply,
    this.encoder,
  });
  final PedalLinkStatus status;
  final String? firmwareVersion;

  /// The link protocol the board's hello names, or null while it is quiet.
  final int? protocolVersion;
  final PedalStateFrame? frame;
  final Map<PedalCtrlInput, PedalCtrlReading> ctrl;

  /// What the console's USB-C supply negotiated, while the board reports it.
  final PedalPowerSupply? powerSupply;

  /// The console encoder's latest turn or press, for focus navigation.
  final EncoderGesture? encoder;

  PedalState copyWith({
    PedalLinkStatus? status,
    PedalStateFrame? frame,
    String? Function()? firmwareVersion,
    int? Function()? protocolVersion,
    Map<PedalCtrlInput, PedalCtrlReading>? ctrl,
    PedalPowerSupply? Function()? powerSupply,
    EncoderGesture? encoder,
  }) => PedalState(
    status: status ?? this.status,
    frame: frame ?? this.frame,
    firmwareVersion: firmwareVersion != null
        ? firmwareVersion()
        : this.firmwareVersion,
    protocolVersion: protocolVersion != null
        ? protocolVersion()
        : this.protocolVersion,
    ctrl: ctrl ?? this.ctrl,
    powerSupply: powerSupply != null ? powerSupply() : this.powerSupply,
    encoder: encoder ?? this.encoder,
  );
  @override
  List<Object?> get props => [
    status,
    firmwareVersion,
    protocolVersion,
    frame,
    ctrl,
    powerSupply,
    encoder,
  ];
}

/// One turn or press of the console encoder.
///
/// [serial] counts gestures, so two equal turns in a row are two states.
class EncoderGesture extends Equatable {
  /// Creates an [EncoderGesture]. A null [delta] is a press.
  const new({required this.serial, this.delta});

  /// This gesture's place in the run since the cubit started.
  final int serial;

  /// Detents turned, positive clockwise, or null for a press.
  final int? delta;

  @override
  List<Object?> get props => [serial, delta];
}

/// What a CTRL control last reported.
class PedalCtrlReading extends Equatable {
  /// Creates a [PedalCtrlReading].
  const new({required this.kind, required this.value});

  /// What the board decided is plugged into the jack.
  final PedalCtrlKind kind;

  /// The exact `0..255` physical sample; no calibration is applied here.
  final int value;

  /// What the board read, before application calibration.
  int get raw => value;

  /// The travel as a percentage, for display.
  int get percent => (value * 100 / 255).round();

  /// The raw position as a percentage of the whole scale, for calibrating.
  int get rawPercent => (raw * 100 / 255).round();

  @override
  List<Object?> get props => [kind, value];
}
