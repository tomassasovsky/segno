import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_page_route.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/view/control_availability_view.dart';
import 'package:segno/control/view/pedal_setup/expression_target_picker.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/theme/theme.dart';

/// Opens the page that picks a value for an expression pedal to move.
/// [taken] are the values it already moves, shown and refused. Returns the
/// value picked, or `null` when the page was left.
Future<ControlValueTarget?> pickExpressionValue(
  BuildContext context, {
  required String title,
  required Set<ControlValueTarget> taken,
}) => Navigator.of(context).push(
  BoardPageRoute<ControlValueTarget>(
    builder: (_) => ExpressionValuePickerPage(title: title, taken: taken),
  ),
);

/// A destination, then one of its controls: the pickers the Pedals page
/// already has, on a board page of their own.
class ExpressionValuePickerPage extends StatefulWidget {
  /// Creates an [ExpressionValuePickerPage].
  const new({required this.title, required this.taken, super.key});

  /// The header's title.
  final String title;

  /// The values the pedal already moves.
  final Set<ControlValueTarget> taken;

  @override
  State<ExpressionValuePickerPage> createState() =>
      _ExpressionValuePickerPageState();
}

class _ExpressionValuePickerPageState extends State<ExpressionValuePickerPage> {
  ExpressionDestinationKind _kind = ExpressionDestinationKind.liveInput;
  ExpressionDestination? _destination;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final destination = _destination;
    return ColoredBox(
      color: context.stagePalette.band,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            BoardHeader(
              title: destination?.label ?? widget.title,
              leadingLabel: l10n.extBack,
              onLeading: () => destination == null
                  ? Navigator.of(context).pop()
                  : setState(() => _destination = null),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
                child: destination == null
                    ? ExpressionDestinationPicker(
                        destinations: expressionDestinations(
                          l10n,
                          context.watch<TracksCubit>().state.names,
                          controlAvailability(context, watch: true),
                        ),
                        kind: _kind,
                        onKind: (kind) => setState(() => _kind = kind),
                        onOpen: (next) => setState(() => _destination = next),
                      )
                    : ExpressionControlPicker(
                        destination: destination,
                        taken: widget.taken,
                        onPick: (target) {
                          if (!controlAvailability(context).canAssign(target)) {
                            return;
                          }
                          Navigator.of(context).pop(target);
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
