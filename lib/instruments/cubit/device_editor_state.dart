import 'package:equatable/equatable.dart';
import 'package:instrument_repository/instrument_repository.dart';

/// How the last Save as sound went, shown on its button for a moment.
enum SavedAsSound {
  /// The copy is in the sound list.
  saved,

  /// It could not be stored.
  failed,
}

/// The device editor's state (SEG-109 P6): the instrument being edited, the
/// values it plays now, the values it had when the editor opened, and the
/// control being moved.
class DeviceEditorState extends Equatable {
  /// Creates a [DeviceEditorState].
  const new({
    required this.instrumentId,
    this.instrument,
    this.parameters = const [],
    this.values = const {},
    this.moving,
    this.saveFailed = false,
    this.opened = const {},
    this.savedAs,
  });

  /// How the last Save as sound went, for a moment after it; else null.
  final SavedAsSound? savedAs;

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

  /// The saved values when the editor opened: what Revert puts back.
  final Map<String, double> opened;

  /// Whether the sound plays other values than when the editor opened.
  bool get edited {
    for (final MapEntry(:key, :value) in values.entries) {
      if ((opened[key] ?? 0) != value) return true;
    }
    for (final MapEntry(:key, :value) in opened.entries) {
      if ((values[key] ?? 0) != value) return true;
    }
    return false;
  }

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
    Map<String, double>? opened,
    SavedAsSound? Function()? savedAs,
  }) => DeviceEditorState(
    instrumentId: instrumentId,
    instrument: instrument != null ? instrument() : this.instrument,
    parameters: parameters ?? this.parameters,
    values: values ?? this.values,
    moving: moving != null ? moving() : this.moving,
    saveFailed: saveFailed ?? this.saveFailed,
    opened: opened ?? this.opened,
    savedAs: savedAs != null ? savedAs() : this.savedAs,
  );

  @override
  List<Object?> get props => [
    instrumentId,
    instrument,
    parameters,
    values,
    moving,
    saveFailed,
    opened,
    savedAs,
  ];
}
