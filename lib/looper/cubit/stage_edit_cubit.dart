import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';
import 'package:segno/looper/model/fx_destination.dart';

/// The edit panel's tabs (SEG-233, `PanelFx`, `PanelMix`, `FxInput`): a
/// chain's effects, a track's mix, an input's routing.
enum StageEditTab {
  /// The chain and the selected effect's settings.
  effects,

  /// A track's level, pan, sends, source, direction and fade time.
  mix,

  /// A live input's monitoring, recording and sends.
  input,
}

/// What the edit panel over the stage shows: a chain, which tab, and whether
/// the add sheet is open over it.
final class StageEditState extends Equatable {
  /// Creates a [StageEditState]; closed unless [destination] is given.
  const new({
    this.destination,
    this.tab = StageEditTab.effects,
    this.adding = false,
    this.rack,
  });

  /// The chain the panel edits, or null while the panel is closed.
  final FxDestination? destination;

  /// The tab showing.
  final StageEditTab tab;

  /// Whether the add sheet is open over the panel.
  final bool adding;

  /// The rack the add sheet adds into, or null when it adds to the chain.
  final String? rack;

  /// Whether the panel is open.
  bool get open => destination != null;

  @override
  List<Object?> get props => [destination, tab, adding, rack];
}

/// Opens and closes the edit panel that slides up over the stage, and says
/// what it edits.
///
/// It lives for the process: the stage, Sound and the keyboard all open the
/// panel, and Sound does so from a route above the stage.
class StageEditCubit() extends Cubit<StageEditState> {
  /// Creates a [StageEditCubit], closed.
  this : super(const StageEditState());

  /// Opens the panel on [destination]'s chain, at [tab], with the add sheet
  /// over it when [add].
  void open(
    FxDestination destination, {
    StageEditTab tab = StageEditTab.effects,
    bool add = false,
  }) => emit(StageEditState(destination: destination, tab: tab, adding: add));

  /// Shows [tab].
  void showTab(StageEditTab tab) =>
      emit(StageEditState(destination: state.destination, tab: tab));

  /// Opens the add sheet over the effects: into the rack [rack] when one is
  /// named (`FxAddToRack`), else onto the chain.
  void startAdding({String? rack}) {
    if (!state.open) return;
    emit(
      StageEditState(destination: state.destination, adding: true, rack: rack),
    );
  }

  /// Edits [part] of the recorded track the panel shows (`FxParts`): the
  /// whole track's chain or one part's.
  void showPart(FxTrackPart part) {
    final destination = state.destination;
    if (destination == null ||
        destination.kind != FxDestinationKind.recordedTrack ||
        destination.isAllTracks) {
      return;
    }
    emit(
      StageEditState(
        destination: destination.copyWith(part: part),
        tab: state.tab,
      ),
    );
  }

  /// Closes the add sheet.
  void stopAdding() =>
      emit(StageEditState(destination: state.destination, tab: state.tab));

  /// Closes the panel.
  void dismiss() => emit(const StageEditState());
}
