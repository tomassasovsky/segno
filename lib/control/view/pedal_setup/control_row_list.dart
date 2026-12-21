import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/model/fx_art.dart';
import 'package:segno/looper/view/fx/fx_art_view.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// One row naming a control: where it lives, over what it is, with what it
/// is doing on the right.
///
/// The row a destination's effects and parameters are offered with when one is
/// added to a pedal or a MIDI control.
class ControlRowTile extends StatelessWidget {
  /// Creates a [ControlRowTile].
  const new({
    required this.destination,
    required this.name,
    required this.onTap,
    this.value,
    this.art,
    this.taken = false,
    this.enabled = true,
    super.key,
  });

  /// Where the control lives.
  final String destination;

  /// What it is.
  final String name;

  /// What it is doing, on the right — or nothing.
  final String? value;

  /// The pedal or rack picture, or `null` for a row the pen draws without
  /// one.
  final FxArt? art;

  /// The box the picture is fitted into.
  static const Size _artSize = Size(68, 68);

  /// Whether this is an offered choice the list already carries: shown with a
  /// check and refused, not hidden, so a control does not vanish from a rig
  /// that has it.
  final bool taken;

  /// Whether an offered choice may be selected under the current owner lock.
  final bool enabled;

  /// Opens or chooses the row.
  final VoidCallback onTap;

  /// The pen's row height.
  static const double height = 96;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final shown = value;
    return Semantics(
      button: true,
      enabled: !taken && enabled,
      label: '$destination $name${shown == null ? '' : ', $shown'}',
      child: LoopFocusable(
        enabled: !taken && enabled,
        onActivate: onTap,
        radius: 12,
        child: GestureDetector(
          onTap: taken || !enabled ? null : onTap,
          behavior: HitTestBehavior.opaque,
          child: Opacity(
            opacity: taken || !enabled ? surface.disabledOpacity : 1,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: surface.card,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: surface.borderSubtle),
              ),
              child: SizedBox(
                height: height,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 25),
                  child: LayoutBuilder(
                    builder: (context, box) => Row(
                      children: [
                        if (art case final art?) ...[
                          SizedBox.fromSize(
                            size: _artSize,
                            // Silent: the row's text names the effect.
                            child: FxArtView(
                              key: const Key('control_row_art'),
                              art: art,
                            ),
                          ),
                          const SizedBox(width: 24),
                        ],
                        Expanded(
                          child: ExcludeSemantics(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                AppText(
                                  destination,
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: surface.textSecondary,
                                    fontSize: 20,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                AppText(
                                  name,
                                  maxLines: 1,
                                  style: TextStyle(
                                    color: surface.textPrimary,
                                    fontSize: 27,
                                    height: 1.15,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (shown != null) ...[
                          const SizedBox(width: 24),
                          // The name column is Expanded, so the value sits at
                          // the right edge at its own width. A long value is
                          // capped at half the row, not given a Flexible: a
                          // Flexible beside an Expanded splits the free space
                          // and leaves a short value mid-card.
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: box.maxWidth / 2,
                            ),
                            child: AppText(
                              shown,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: surface.textPrimary,
                                fontSize: 27,
                                height: 1.15,
                              ),
                            ),
                          ),
                        ],
                        if (taken)
                          Icon(
                            LucideIcons.check,
                            size: 24,
                            color: surface.textSecondary,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A scrolling list of [ControlRowTile]s at the pen's spacing, with a
/// scrollbar that always shows.
class ControlRowList extends StatefulWidget {
  /// Creates a [ControlRowList].
  const new({required this.itemCount, required this.itemBuilder, super.key});

  /// How many rows.
  final int itemCount;

  /// Builds one row.
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<ControlRowList> createState() => _ControlRowListState();
}

class _ControlRowListState extends State<ControlRowList> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: _controller,
    thumbVisibility: true,
    trackVisibility: true,
    child: Padding(
      padding: const EdgeInsets.only(right: 16),
      child: ListView.separated(
        controller: _controller,
        padding: const EdgeInsets.all(4),
        itemCount: widget.itemCount,
        separatorBuilder: (_, _) => const SizedBox(height: 12),
        itemBuilder: widget.itemBuilder,
      ),
    ),
  );
}
