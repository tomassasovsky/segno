import 'package:companion/common/cubit_dialog.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/cubit/outputs_cubit.dart';
import 'package:companion/outputs/view/source_look.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The outputs, for one [source] to play in or not.
class const WhereItPlaysDialog({required final PlaySource source, super.key})
    extends StatelessWidget {
  /// Opens it over the page, for as long as [source] and the outputs are there.
  static Future<void> show(BuildContext context, PlaySource source) =>
      showCubitDialog<OutputsCubit, OutputsState>(
        context,
        WhereItPlaysDialog(source: source),
        staysWhile: (state) => state.hasOutputs && state.find(source) != null,
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final OutputsState(:outputs, :find) = context.watch<OutputsCubit>().state;
    final found = find(source);
    final name = found?.nameIn(l10n) ?? '';
    final plays = found?.plays ?? const [];
    return CompanionDialog(
      title: l10n.outputsWhere(name),
      closeLabel: l10n.close,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: context.scale(14),
        children: [
          _Cards(
            columns: context.isWide ? 2 : 1,
            children: [
              for (final output in outputs)
                _OutputCard(
                  output: output,
                  isOn: plays.contains(output.id),
                  onTap: () =>
                      context.read<OutputsCubit>().switchPlays(source, output),
                ),
            ],
          ),
          if ((source, found?.heard) case (
            PlaySource(kind: .input, :final index!),
            final heard?,
          ))
            _Choice(
              title: l10n.outputsHear,
              segments: {
                InputHeard.off: l10n.outputsHearNever,
                InputHeard.auto: l10n.outputsHearRecording,
                InputHeard.on: l10n.outputsHearAlways,
              },
              selected: heard,
              onSelected: (heard) =>
                  context.read<OutputsCubit>().hear(index, heard),
            ),
          if ((source, found?.through) case (
            PlaySource(kind: .track, :final index!),
            final through?,
          )) ...[
            _Choice(
              title: l10n.outputsThrough,
              segments: {
                MonitorThrough.off: l10n.outputsThroughOff,
                MonitorThrough.armed: l10n.outputsThroughArmed,
                MonitorThrough.recording: l10n.outputsThroughRecording,
              },
              selected: through,
              onSelected: (mode) =>
                  context.read<OutputsCubit>().monitorThrough(index, mode),
            ),
            _OneOf(
              shown: through,
              texts: {
                MonitorThrough.off: l10n.outputsThroughOffHelp,
                MonitorThrough.armed: l10n.outputsThroughArmedHelp,
                MonitorThrough.recording: l10n.outputsThroughRecordingHelp,
              },
              color: context.colors.sub,
            ),
          ],
          _OneOf(
            shown: plays.isEmpty,
            texts: {true: l10n.outputsNobody(name)},
            color: context.colors.attention,
          ),
        ],
      ),
    );
  }
}

/// A [title] and the choices of it, beside it where there is room.
class const _Choice<T extends Object>({
  required final String title,
  required final Map<T, String> segments,
  required final T selected,
  required final ValueChanged<T> onSelected,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final name = Text(
      title,
      style: context.type.label.copyWith(
        color: context.colors.label,
        fontWeight: FontWeight.w600,
      ),
    );
    final choices = Semantics(
      container: true,
      explicitChildNodes: true,
      label: title,
      child: CompanionSegmented<T>(
        segments: segments,
        selected: selected,
        onSelected: onSelected,
        expanded: true,
        even: false,
        onCard: true,
      ),
    );
    return context.isWide
        ? Row(
            spacing: context.scale(16),
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: context.scale(154),
                  maxWidth: context.scale(260),
                ),
                child: ExcludeSemantics(child: name),
              ),
              Expanded(child: choices),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: context.scale(6),
            children: [
              ExcludeSemantics(child: name),
              choices,
            ],
          );
  }
}

/// The one of [texts] that is [shown], or none, in the room of the largest: the
/// dialog never changes its size.
class const _OneOf<T extends Object>({
  required final T shown,
  required final Map<T, String> texts,
  required final Color color,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Stack(
      children: [
        for (final MapEntry(key: value, value: text) in texts.entries)
          Visibility(
            visible: value == shown,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Text(text, style: context.type.label.copyWith(color: color)),
          ),
      ],
    ),
  );
}

/// [children] in rows of [columns], each row as high as its highest.
class const _Cards({
  required final int columns,
  required final List<Widget> children,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final gap = context.scale(10);
    return Column(
      spacing: gap,
      children: [
        for (var first = 0; first < children.length; first += columns)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: gap,
              children: [
                for (var index = first; index < first + columns; index++)
                  Expanded(
                    child:
                        children.elementAtOrNull(index) ??
                        const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class const _OutputCard({
  required final OutputInfo output,
  required final bool isOn,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final OutputInfo(:name, :jacks) = output;
    return CompanionTap(
      onTap: onTap,
      toggled: isOn,
      radius: context.spacing.tileCorner,
      ground: isOn ? colors.ink : colors.option,
      minSize: Size(44, scale(context.isWide ? 100 : 72)),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: scale(20),
          vertical: scale(10),
        ),
        child: Row(
          spacing: scale(16),
          children: [
            CompanionIcon(
              CompanionIcons.speaker,
              size: scale(34),
              color: isOn ? colors.onInk : colors.sub,
              stroke: 1.6,
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: context.type.button.copyWith(
                      color: isOn ? colors.onInk : colors.ink,
                      fontSize: scale(20),
                    ),
                  ),
                  // An output without a name has that of its jacks.
                  if (jacks != name)
                    Text(
                      jacks,
                      style: context.type.small.copyWith(
                        color: isOn ? colors.onInkDim : colors.sub,
                      ),
                    ),
                ],
              ),
            ),
            SizedBox.square(
              dimension: scale(22),
              child: isOn
                  ? CompanionIcon(
                      CompanionIcons.check,
                      size: scale(22),
                      color: colors.onInk,
                      stroke: 2.6,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
