import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/cubit/mix_channels_cubit.dart';
import 'package:companion/mix/cubit/mix_cubit.dart';
import 'package:companion/mix/view/channel_strip.dart';
import 'package:companion/mix/view/mix_strip.dart';
import 'package:companion/mix/view/track_strip.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion/playing/playing.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The levels of everything the console mixes.
class const MixPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => PlayingScaffold(
    child: MultiBlocProvider(
      providers: [
        BlocProvider(
          create: (context) =>
              MixCubit(console: context.read<ConsoleRepository>()),
        ),
        BlocProvider(
          create: (context) =>
              MixChannelsCubit(console: context.read<ConsoleRepository>()),
        ),
        BlocProvider(
          create: (context) =>
              OutputsCubit(console: context.read<ConsoleRepository>()),
        ),
      ],
      child: const MixView(),
    ),
  );
}

/// What the mixer shows.
enum MixSide { tracks, channels }

class const MixView({super.key}) extends StatefulWidget {
  @override
  State<MixView> createState() => _MixViewState();
}

class _MixViewState extends State<MixView> {
  MixSide _side = MixSide.tracks;

  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    final spacing = context.spacing;
    return Padding(
      padding: wide
          ? EdgeInsets.fromLTRB(
              spacing.page,
              0,
              spacing.page,
              context.scale(18),
            )
          : EdgeInsets.fromLTRB(spacing.pagePhone, 0, spacing.pagePhone, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Top(side: _side, onSelected: (side) => setState(() => _side = side)),
          Expanded(
            child: switch (_side) {
              MixSide.tracks => const _Tracks(),
              MixSide.channels => const _Channels(),
            },
          ),
        ],
      ),
    );
  }
}

/// The two sides of the mixer, and the way to the outputs.
class const _Top({
  required final MixSide side,
  required final ValueChanged<MixSide> onSelected,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: EdgeInsets.only(bottom: context.isWide ? context.scale(10) : 8),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: CompanionSegmented(
                segments: {
                  MixSide.tracks: l10n.mixTracks,
                  MixSide.channels: l10n.mixChannels,
                },
                selected: side,
                onSelected: onSelected,
              ),
            ),
          ),
          OutputsButton(hasIcon: context.isWide),
        ],
      ),
    );
  }
}

class const _Tracks() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final (count, hasNoLoops) = context.select<MixCubit, (int, bool)>(
      (cubit) => (cubit.state.tracks.length, cubit.state.hasNoLoops),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasNoLoops)
          Padding(
            padding: EdgeInsets.only(bottom: context.scale(12)),
            child: Text(
              context.l10n.mixNoLoops,
              textAlign: TextAlign.center,
              style: context.type.label.copyWith(color: context.colors.label),
            ),
          ),
        Expanded(
          child: _Strips(
            ids: [for (var channel = 0; channel < count; channel++) channel],
            builder: (_, channel) => TrackStrip(channel: channel),
          ),
        ),
      ],
    );
  }
}

class const _Channels() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => _Strips(
    ids: context.select<MixChannelsCubit, List<MixChannelId>>(
      (cubit) => [for (final channel in cubit.state.channels) channel.id],
    ),
    builder: (_, id) => ChannelStrip(id: id),
  );
}

/// The strips side by side on a tablet, and under each other on a phone. They
/// share the room, and scroll where they would get too small.
class const _Strips<T extends Object>({
  /// What each strip is of. A finger stays on its strip when another one comes
  /// before it.
  required final List<T> ids,
  required final Widget Function(BuildContext context, T id) builder,
}) extends StatelessWidget {
  /// A column is never smaller than with this many of them, which shows that
  /// another one follows.
  static const double _mostColumns = 8.5;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final count = ids.length;
      if (count == 0) return const SizedBox.shrink();
      final wide = context.isWide;
      final gap = wide ? 7.0 : 6.0;
      final room = wide ? constraints.maxWidth : constraints.maxHeight;
      final shared = (room - gap * (count - 1)) / count;
      final scrolls = wide
          ? count > _mostColumns
          : shared < MixStrip.minRowHeight(context);
      final size = !scrolls
          ? shared
          : wide
          ? (room - gap * _mostColumns.floor()) / _mostColumns
          : MixStrip.minRowHeight(context);
      return ListView.separated(
        scrollDirection: wide ? Axis.horizontal : Axis.vertical,
        padding: EdgeInsets.zero,
        physics: scrolls ? null : const NeverScrollableScrollPhysics(),
        itemCount: count,
        findItemIndexCallback: (key) => switch (key) {
          ValueKey<T>(:final value) when ids.contains(value) => ids.indexOf(
            value,
          ),
          _ => null,
        },
        separatorBuilder: (_, _) => SizedBox.square(dimension: gap),
        itemBuilder: (context, index) => SizedBox(
          key: ValueKey(ids[index]),
          width: wide ? size : null,
          height: wide ? null : size,
          child: builder(context, ids[index]),
        ),
      );
    },
  );
}
