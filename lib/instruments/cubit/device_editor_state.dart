import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';

/// The device editor's state (SEG-109 P6): the instrument being edited, the
/// values it plays now, the control being moved, and whether the touch
/// keyboard shows.
class DeviceEditorState extends Equatable {
  /// Creates a [DeviceEditorState].
  const new({
    required this.instrumentId,
    this.instrument,
    this.parameters = const [],
    this.values = const {},
    this.moving,
    this.saveFailed = false,
    this.keyboard = false,
  });

  /// The instrument the editor edits.
  final String instrumentId;

  /// The instrument while it plays a device sound; null once it does not
  /// (removed, or given another sound), and the editor closes.
  final Instrument? instrument;

  /// The device's editable parameters, in the engine's order.
  final List<AbletonParameter> parameters;

  /// Every value the instrument plays now, by parameter name: its draft,
  /// else saved.
  final Map<String, double> values;

  /// The parameter being moved (heard, not saved yet), or null.
  final String? moving;

  /// Whether the last write failed: the instrument plays the edit, but it
  /// was not saved.
  final bool saveFailed;

  /// Whether the touch keyboard shows under the panel.
  final bool keyboard;

  /// The device sound the instrument plays, or null.
  AbletonSound? get sound => switch (instrument?.sound) {
    final AbletonSound sound => sound,
    _ => null,
  };

  /// The parameter named [name], or null when the device has none.
  AbletonParameter? parameter(String name) =>
      parameters.where((p) => p.name == name).firstOrNull;

  /// What [parameter] plays now. A sound leaves out the amounts that are
  /// zero in Meld's matrix and Operator's drawn waves.
  double valueOf(AbletonParameter parameter) =>
      (values[parameter.name] ?? 0).clamp(parameter.min, parameter.max);

  /// A copy with the given fields replaced.
  DeviceEditorState copyWith({
    Instrument? Function()? instrument,
    List<AbletonParameter>? parameters,
    Map<String, double>? values,
    String? Function()? moving,
    bool? saveFailed,
    bool? keyboard,
  }) => DeviceEditorState(
    instrumentId: instrumentId,
    instrument: instrument != null ? instrument() : this.instrument,
    parameters: parameters ?? this.parameters,
    values: values ?? this.values,
    moving: moving != null ? moving() : this.moving,
    saveFailed: saveFailed ?? this.saveFailed,
    keyboard: keyboard ?? this.keyboard,
  );

  @override
  List<Object?> get props => [
    instrumentId,
    instrument,
    parameters,
    values,
    moving,
    saveFailed,
    keyboard,
  ];
}
