import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:settings_repository/settings_repository.dart';

/// What the metal covers of each panel.
class VisibleAreaState extends Equatable {
  /// Creates a [VisibleAreaState].
  const new({this.areas = const {}, this.calibratingMain = false});

  /// Each panel's kept area; a panel left out is wholly visible.
  final Map<DisplayRole, VisibleArea> areas;

  /// Whether the main display is being calibrated: its page then draws on
  /// the whole panel, to find the visible part and to measure touches in the
  /// panel's own coordinates.
  final bool calibratingMain;

  /// [role]'s kept area.
  VisibleArea areaOf(DisplayRole role) => areas[role] ?? kWholePanel;

  /// The area the main display is drawn in now.
  VisibleArea get main =>
      calibratingMain ? kWholePanel : areaOf(DisplayRole.main);

  @override
  List<Object?> get props => [areas, calibratingMain];
}

/// Each panel's visible area: kept in the settings, and changed only by a
/// screen calibration that was kept.
class VisibleAreaCubit({required final SettingsRepository _settings})
    extends Cubit<VisibleAreaState> {
  /// Creates a [VisibleAreaCubit].
  this : super(const VisibleAreaState());

  /// Reads each panel's kept area.
  Future<void> load() async {
    final areas = {
      for (final role in DisplayRole.values)
        role: await _settings.loadVisibleArea(role),
    };
    if (isClosed) return;
    emit(
      VisibleAreaState(areas: areas, calibratingMain: state.calibratingMain),
    );
  }

  /// Saves [role]'s area and draws in it. Throws, drawing as before, when the
  /// save fails.
  Future<void> keep(DisplayRole role, VisibleArea area) async {
    await _settings.saveVisibleArea(role, area);
    _draw(role, area);
  }

  /// Draws in [role]'s [area] again, after a [keep] whose calibration did not
  /// go in. A full drive does not stop it.
  Future<void> putBack(DisplayRole role, VisibleArea area) async {
    await _settings.restoreVisibleArea(role, area);
    _draw(role, area);
  }

  void _draw(DisplayRole role, VisibleArea area) {
    if (isClosed) return;
    emit(
      VisibleAreaState(
        areas: {...state.areas, role: clampVisibleArea(area)},
        calibratingMain: state.calibratingMain,
      ),
    );
  }

  /// Gives the main display's calibration the whole panel, or takes it back.
  void setCalibratingMain({required bool calibrating}) {
    if (isClosed) return;
    emit(VisibleAreaState(areas: state.areas, calibratingMain: calibrating));
  }
}
