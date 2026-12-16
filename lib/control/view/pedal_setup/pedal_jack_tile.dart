import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_switch_names.dart';
import 'package:segno/control/view/pedal_setup/external_pedal_art.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';

/// One CTRL jack on the pedal map: a picture of what is plugged into it, its
/// name and type, and a dot for each switch that is green while its contact
/// is closed.
class PedalJackTile extends StatelessWidget {
  /// Creates a [PedalJackTile].
  const new({
    required this.jack,
    required this.type,
    required this.selected,
    required this.onTap,
    super.key,
  });

  /// The jack.
  final PedalCtrlJack jack;

  /// What is plugged into it.
  final ExternalJackType type;

  /// Whether the editor under the map shows this jack.
  final bool selected;

  /// Opens the jack in the editor.
  final VoidCallback onTap;

  /// The tile's size on the compact map.
  static const Size size = Size(298, 162);

  static const Size _art = Size(92, 130);
  static const double _inset = 20;
  static const double _dot = 12;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final name = externalJackName(l10n, jack);
    final kind = externalTypeLabel(l10n, type);
    return SizedBox.fromSize(
      size: size,
      child: Stack(
        children: [
          Positioned.fill(
            child: FocusableTapTarget(
              onTap: onTap,
              selected: selected,
              semanticLabel: '$name, $kind',
              focusColor: surface.warning,
              borderRadius: 8,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: selected ? surface.accentSurface : surface.card,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: selected ? surface.accent : surface.borderSubtle,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.only(left: _inset, right: 8),
                  child: Row(
                    children: [
                      SizedBox.fromSize(
                        size: _art,
                        child: ExternalPedalArt(type: type),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AppText(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: surface.textPrimary,
                                fontSize: 26,
                                height: 32 / 26,
                              ),
                            ),
                            const SizedBox(height: 3),
                            AppText(
                              kind,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: surface.textSecondary,
                                fontSize: 19,
                                height: 23 / 19,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: _inset,
            top: 16,
            child: IgnorePointer(
              child: Row(
                children: [
                  for (final (index, contact)
                      in PedalCtrlContact.values.indexed)
                    if (index < type.switchCount) ...[
                      if (index > 0) SizedBox(width: context.spacing.sm),
                      _ContactDot(
                        key: Key('external_contact_${jack.name}_$index'),
                        input: PedalCtrlInput(jack, contact),
                        name: externalSwitchName(l10n, jack, type, index),
                      ),
                    ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Whether the switch on [input] has its contact closed.
///
/// The contact, not the effect: a latching switch that is closed shows a lit
/// dot whether or not the action it runs left anything turned on.
class _ContactDot extends StatelessWidget {
  const new({required this.input, required this.name, super.key});

  final PedalCtrlInput input;

  /// What the switch is called, for a screen reader.
  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final closed = context.select<PedalCubit, bool>((cubit) {
      final reading = cubit.state.ctrl[input];
      return cubit.state.status == PedalLinkStatus.connected &&
          reading != null &&
          reading.kind == PedalCtrlKind.switchPedal &&
          reading.value > 0;
    });
    return Semantics(
      label: l10n.actionScoped(name, l10n.externalContact),
      toggled: closed,
      child: SizedBox.square(
        dimension: PedalJackTile._dot,
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: closed ? surface.success : surface.controlStrong,
          ),
        ),
      ),
    );
  }
}
