import 'dart:async';

import 'package:companion/edit/checks/check_button.dart';
import 'package:companion/edit/cubit/edit_cubit.dart';
import 'package:companion/edit/cubit/playhead_cubit.dart';
import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/send/send_button.dart';
import 'package:companion/edit/view/edit_page.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The take and the time, and what is done with all of it. In one row on a
/// tablet, in two on a phone.
class const EditHeader({
  /// Null when it is as small as it gets.
  required final VoidCallback? onZoomOut,

  /// Null when it is as large as it gets.
  required final VoidCallback? onZoomIn,
  super.key,
}) extends StatelessWidget {
  /// Room for all of it in one row.
  static const double _oneRow = 600;

  /// Room in that row for the word on the play button too.
  static const double _playWord = 740;

  /// Room for words beside the pictures.
  static const double _words = 1100;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    if (MediaQuery.widthOf(context) < _oneRow) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: scale(8)),
        child: Column(
          spacing: scale(6),
          children: [
            const Row(
              children: [
                EditBack(),
                Expanded(child: _Name()),
                CheckButton(hasWords: false),
                _UndoRedo(),
              ],
            ),
            Row(
              spacing: scale(6),
              children: const [
                _Loop(),
                _Layouts(),
                Expanded(child: _PlayOrStop()),
              ],
            ),
          ],
        ),
      );
    }
    final hasWords =
        MediaQuery.widthOf(context) >
        MediaQuery.textScalerOf(context).scale(_words);
    final isMix = context.select<EditCubit, bool>(
      (cubit) => (cubit.state as EditReady).layout == EditLayout.mix,
    );
    return Padding(
      padding: context.isWide
          ? EdgeInsets.only(top: scale(14), bottom: scale(12))
          : EdgeInsets.symmetric(vertical: scale(8)),
      child: Row(
        spacing: scale(8),
        children: [
          const EditBack(),
          Expanded(
            child: Row(
              spacing: scale(8),
              children: [
                Flexible(
                  // All the room there is, before it is cut short.
                  fit: context.isWide ? FlexFit.loose : FlexFit.tight,
                  child: const _Name(),
                ),
                CheckButton(hasWords: hasWords),
                const _Layouts(),
              ],
            ),
          ),
          if (context.isWide && !isMix) _Zoom(onOut: onZoomOut, onIn: onZoomIn),
          const _UndoRedo(),
          if (context.isWide) SendButton(hasWords: hasWords),
          const _Loop(),
          _PlayOrStop(hasWord: MediaQuery.widthOf(context) >= _playWord),
        ],
      ),
    );
  }
}

class const _Name() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final width = MediaQuery.widthOf(context);
    final (name, edit) = context.select<EditCubit, (String, TakeEdit)>((cubit) {
      final EditReady(:name, :edit) = cubit.state as EditReady;
      return (name, edit);
    });
    // Whole seconds, so it is built once in each.
    final at = context.select<PlayheadCubit, String>((playhead) {
      return framesText(edit, edit.frameAt(playhead.state));
    });
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: scale(8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            header: true,
            namesRoute: true,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                fontSize: width > 1100 ? null : scale(context.isWide ? 20 : 19),
              ),
            ),
          ),
          Text(
            context.l10n.takesPosition(at, framesText(edit, edit.length)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.type.small.copyWith(
              color: context.colors.dim,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// The loops or the levels. A take without loops has its levels under it.
class const _Layouts() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (hasLoops, layout) = context.select<EditCubit, (bool, EditLayout)>((
      cubit,
    ) {
      final ready = cubit.state as EditReady;
      return (ready.hasLoops, ready.layout);
    });
    if (!hasLoops) return const SizedBox.shrink();
    return ConstrainedBox(
      // Large words get smaller before they push the others out.
      constraints: BoxConstraints(maxWidth: context.scale(190)),
      child: CompanionSegmented<EditLayout>(
        segments: {
          EditLayout.loops: l10n.editLoops,
          EditLayout.mix: l10n.editMix,
        },
        selected: layout,
        onSelected: context.read<EditCubit>().show,
      ),
    );
  }
}

class const _Zoom({
  required final VoidCallback? onOut,
  required final VoidCallback? onIn,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ZoomButton(sign: '−', label: l10n.editZoomOut, onTap: onOut),
        if (MediaQuery.widthOf(context) > 1290)
          ExcludeSemantics(
            child: Text(
              l10n.editZoom,
              style: context.type.button.copyWith(color: context.colors.label),
            ),
          ),
        _ZoomButton(sign: '+', label: l10n.editZoomIn, onTap: onIn),
      ],
    );
  }
}

class const _ZoomButton({
  required final String sign,
  required final String label,
  required final VoidCallback? onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CompanionTap(
    onTap: onTap,
    label: label,
    radius: context.spacing.pill,
    minSize: Size(context.scale(44), context.scale(52)),
    child: Center(
      widthFactor: 1,
      heightFactor: 1,
      // A sign, not a word: it is as large as the button lets it be.
      child: Text(
        sign,
        textScaler: TextScaler.noScaling,
        style: context.type.step.copyWith(color: context.colors.sub),
      ),
    ),
  );
}

class const _UndoRedo() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final (canUndo, canRedo) = context.select<EditCubit, (bool, bool)>((cubit) {
      final EditReady(:history, :held) = cubit.state as EditReady;
      return (history.canUndo || held != null, history.canRedo);
    });
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: context.scale(context.isWide ? 8 : 6),
      children: [
        CompanionButton.icon(
          icon: CompanionIcons.undo,
          label: l10n.undo,
          onPressed: canUndo ? cubit.undo : null,
        ),
        CompanionButton.icon(
          icon: CompanionIcons.redo,
          label: l10n.redo,
          onPressed: canRedo ? cubit.redo : null,
        ),
      ],
    );
  }
}

class const _Loop() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (isOn, isAll) = context.select<EditCubit, (bool, bool)>((cubit) {
      final ready = cubit.state as EditReady;
      return (ready.isLooping, ready.hasLoops && ready.pick == null);
    });
    void toggle() {
      context.read<EditCubit>().toggleLoop();
      if (!isOn && isAll) {
        CompanionToasts.of(context).show(l10n.editLoopAll, atTop: true);
      }
    }

    return MediaQuery.widthOf(context) > 1290
        ? Semantics(
            hint: l10n.editLoopLabel,
            child: CompanionButton(
              icon: CompanionIcons.repeat,
              label: l10n.editLoop,
              on: isOn,
              onPressed: toggle,
            ),
          )
        : CompanionButton.icon(
            icon: CompanionIcons.repeat,
            label: l10n.editLoopLabel,
            on: isOn,
            onPressed: toggle,
          );
  }
}

class const _PlayOrStop({final bool hasWord = true}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<EditCubit>();
    final isPlaying = context.select<EditCubit, bool>(
      (cubit) => (cubit.state as EditReady).isPlaying,
    );
    return CompanionPlayButton(
      playing: isPlaying,
      label: isPlaying ? l10n.stop : l10n.play,
      hasWord: hasWord,
      onPressed: () => unawaited(
        isPlaying
            ? cubit.stop()
            : cubit.play(from: context.read<PlayheadCubit>().state),
      ),
    );
  }
}
