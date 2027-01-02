import 'package:companion/common/dialog_scroll.dart';
import 'package:companion/common/small_pedals.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/pedal_picture.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_art/pedal_art.dart';

/// Every pedal of the console, by what it does, to choose one.
class const PedalShelfDialog({
  required final String title,
  required final List<PedalGroup> groups,

  /// The player chose the pedal that has this look.
  required final ValueChanged<String> onChosen,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionDialog(
    title: title,
    closeLabel: context.l10n.close,
    scrolls: false,
    child: DialogScroll(
      slivers: [
        SliverList.builder(
          itemCount: groups.length,
          itemBuilder: (context, index) =>
              _Group(groups[index], onChosen: onChosen),
        ),
      ],
    ),
  );
}

class const _Group(
  final PedalGroup group, {
  required final ValueChanged<String> onChosen,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(vertical: scale(8)),
          child: Semantics(
            header: true,
            child: Text(
              group.name,
              style: context.type.name.copyWith(color: context.colors.sub),
            ),
          ),
        ),
        Wrap(
          spacing: scale(16),
          runSpacing: scale(10),
          children: [
            for (final pedal in group.pedals)
              _Choice(pedal, onChosen: onChosen),
          ],
        ),
      ],
    );
  }
}

class const _Choice(
  final PedalChoice pedal, {
  required final ValueChanged<String> onChosen,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final PedalChoice(:look, :name) = pedal;
    final height = context.scale(context.isWide ? 128 : 104);
    return CompanionTap(
      onTap: () => onChosen(look),
      label: name,
      radius: context.spacing.tileCorner,
      child: kFxStompSpecs.containsKey(look)
          ? SmallPedals(
              looks: [LookInfo(look: look, on: true)],
              most: 1,
              height: height,
            )
          : SizedBox(
              width: height * .8,
              height: height,
              child: PlainPedal(name: name, isOn: true),
            ),
    );
  }
}
