import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/high_contrast_cubit.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/settings/appearance/view/track_view_preview.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// Setup › Appearance (`SETUP / Appearance`, SEG-229): how the stage draws
/// its tracks, the overdub colour, text size, contrast, the Mixer
/// mode, motion, how Setup opens, and the pedal and foot-mode colours.
///
/// Each choice applies as it is tapped. Reset to defaults puts every one
/// back, contrast included.
class AppearancePage extends StatelessWidget {
  /// Creates the [AppearancePage].
  const new({super.key});

  /// The header band's height.
  static const double headerHeight = 112;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final appearance = context.watch<AppearanceCubit>().state;
    final highContrast = context.watch<HighContrastCubit>().state;
    // Each tap changes the choices as they are then, so two quick taps on
    // different settings both land.
    void choose(AppearanceSettings Function(AppearanceSettings) change) {
      final cubit = context.read<AppearanceCubit>();
      unawaited(cubit.choose(change(cubit.state)));
    }

    return Material(
      color: context.stagePalette.ground,
      child: DefaultTextStyle.merge(
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: context.stagePalette.ink,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _AppearanceHeader(),
            // The board fills the screen. Text size › Large's notes can
            // need a few pixels more than it has, so the body scrolls
            // rather than squeezing a card's content past its edge.
            Expanded(
              child: SetupBodyFloor(
                child: _ScrollWhenTall(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: _gap,
                      children: [
                        AppearanceSection(
                          key: const Key('appearance_track_view'),
                          title: l10n.appearanceTrackView,
                          fill: false,
                          options: [
                            for (final view in TrackView.values)
                              AppearanceOption(
                                key: Key('appearance_track_view_${view.name}'),
                                label: switch (view) {
                                  TrackView.meters =>
                                    l10n.appearanceTrackViewMeters,
                                  TrackView.rings =>
                                    l10n.appearanceTrackViewRings,
                                  TrackView.waves =>
                                    l10n.appearanceTrackViewWaves,
                                },
                                chosen: appearance.trackView == view,
                                onTap: () => choose(
                                  (current) =>
                                      current.copyWith(trackView: view),
                                ),
                                preview: TrackViewPreviewPair(view: view),
                              ),
                          ],
                        ),
                        // The board's grid rows are `1fr`, which never shrink
                        // below their content: the first and last rows take
                        // what their options need, the middle one, which needs
                        // least, takes the rest.
                        IntrinsicHeight(
                          child: _SectionRow(
                            children: [
                              AppearanceSection(
                                key: const Key('appearance_overdub'),
                                title: l10n.appearanceOverdubColour,
                                options: [
                                  for (final colour in OverdubColour.values)
                                    AppearanceOption(
                                      key: Key(
                                        'appearance_overdub_${colour.name}',
                                      ),
                                      label: switch (colour) {
                                        OverdubColour.amber =>
                                          l10n.appearanceOverdubAmber,
                                        OverdubColour.red =>
                                          l10n.appearanceOverdubRed,
                                      },
                                      chosen:
                                          appearance.overdubColour == colour,
                                      onTap: () => choose(
                                        (current) => current.copyWith(
                                          overdubColour: colour,
                                        ),
                                      ),
                                      preview: _Swatch(
                                        colour: switch (colour) {
                                          OverdubColour.amber =>
                                            context.stagePalette.overdub,
                                          OverdubColour.red =>
                                            context.stagePalette.recording,
                                        },
                                      ),
                                    ),
                                ],
                              ),
                              AppearanceSection(
                                key: const Key('appearance_text_size'),
                                title: l10n.appearanceTextSize,
                                options: [
                                  for (final size in StageTextSize.values)
                                    AppearanceOption(
                                      key: Key('appearance_text_${size.name}'),
                                      label: switch (size) {
                                        StageTextSize.normal =>
                                          l10n.appearanceTextNormal,
                                        StageTextSize.large =>
                                          l10n.appearanceTextLarge,
                                      },
                                      chosen: appearance.textSize == size,
                                      onTap: () => choose(
                                        (current) =>
                                            current.copyWith(textSize: size),
                                      ),
                                      preview: _TextSample(
                                        large: size == StageTextSize.large,
                                      ),
                                    ),
                                ],
                              ),
                              AppearanceSection(
                                key: const Key('appearance_contrast'),
                                title: l10n.appearanceContrast,
                                options: [
                                  for (final high in const [false, true])
                                    AppearanceOption(
                                      key: Key(
                                        'appearance_contrast_'
                                        '${high ? 'high' : 'standard'}',
                                      ),
                                      label: high
                                          ? l10n.appearanceContrastHigh
                                          : l10n.appearanceContrastStandard,
                                      chosen: highContrast == high,
                                      onTap: () => unawaited(
                                        context
                                            .read<HighContrastCubit>()
                                            .setEnabled(value: high),
                                      ),
                                      preview: _OutlineSwatch(high: high),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: _SectionRow(
                            children: [
                              AppearanceSection(
                                key: const Key('appearance_mixer_mode'),
                                title: l10n.appearanceMixerMode,
                                note: l10n.appearanceMixerModeNote,
                                options: [
                                  for (final shows in MixerModeShows.values)
                                    AppearanceOption(
                                      key: Key(
                                        'appearance_mixer_${shows.name}',
                                      ),
                                      label: switch (shows) {
                                        MixerModeShows.level =>
                                          l10n.appearanceMixerLevel,
                                        MixerModeShows.levelAndPan =>
                                          l10n.appearanceMixerLevelAndPan,
                                      },
                                      chosen: appearance.mixerMode == shows,
                                      onTap: () => choose(
                                        (current) =>
                                            current.copyWith(mixerMode: shows),
                                      ),
                                    ),
                                ],
                              ),
                              AppearanceSection(
                                key: const Key('appearance_motion'),
                                title: l10n.appearanceMotion,
                                compact: true,
                                options: [
                                  for (final motion in StageMotion.values)
                                    AppearanceOption(
                                      key: Key(
                                        'appearance_motion_${motion.name}',
                                      ),
                                      label: switch (motion) {
                                        StageMotion.full =>
                                          l10n.appearanceMotionFull,
                                        StageMotion.reduced =>
                                          l10n.appearanceMotionReduced,
                                      },
                                      chosen: appearance.motion == motion,
                                      onTap: () => choose(
                                        (current) =>
                                            current.copyWith(motion: motion),
                                      ),
                                      preview: _MotionBars(
                                        full: motion == StageMotion.full,
                                      ),
                                    ),
                                ],
                              ),
                              // Hidden while the sheet is off.
                              if (setupSheetEnabled)
                                AppearanceSection(
                                  key: const Key('appearance_setup_opens'),
                                  title: l10n.appearanceSetupOpensAs,
                                  note: l10n.appearanceSetupOpensAsNote,
                                  compact: true,
                                  options: [
                                    for (final opens in SetupOpensAs.values)
                                      AppearanceOption(
                                        key: Key(
                                          'appearance_setup_${opens.name}',
                                        ),
                                        label: switch (opens) {
                                          SetupOpensAs.sheet =>
                                            l10n.appearanceSetupSheet,
                                          SetupOpensAs.fullScreen =>
                                            l10n.appearanceSetupFullScreen,
                                        },
                                        chosen:
                                            appearance.setupOpensAs == opens,
                                        onTap: () => choose(
                                          (current) => current.copyWith(
                                            setupOpensAs: opens,
                                          ),
                                        ),
                                        preview: _SetupGlyph(
                                          sheet: opens == SetupOpensAs.sheet,
                                        ),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                        IntrinsicHeight(
                          child: _WideFirstRow(
                            wide: const _PedalColoursSection(),
                            narrow: AppearanceSection(
                              key: const Key('appearance_foot_mode_colours'),
                              title: l10n.appearanceFootModeColours,
                              note: l10n.appearanceFootModeColoursNote,
                              compact: true,
                              options: [
                                for (final colours in FootModeColours.values)
                                  AppearanceOption(
                                    key: Key('appearance_foot_${colours.name}'),
                                    label: switch (colours) {
                                      FootModeColours.pedalColours =>
                                        l10n.appearanceFootModePedalColours,
                                      FootModeColours.loopColours =>
                                        l10n.appearanceFootModeLoopColours,
                                    },
                                    chosen:
                                        appearance.footModeColours == colours,
                                    onTap: () => choose(
                                      (current) => current.copyWith(
                                        footModeColours: colours,
                                      ),
                                    ),
                                    roomy: true,
                                    minHeight: 0,
                                    preview: _FootModePreview(
                                      pedalColours:
                                          colours ==
                                          FootModeColours.pedalColours,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const double _gap = 12;
}

/// [child] at least the height it is given, scrolling when it needs more.
class _ScrollWhenTall extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: viewport.maxHeight),
        child: IntrinsicHeight(child: child),
      ),
    ),
  );
}

/// The page's band: back, the title, and Reset to defaults.
class _AppearanceHeader extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: AppearancePage.headerHeight,
      // The board pulls the 64 px back button 12 px into the margin, and
      // puts the title 12 px after it, as SetupFrame does.
      padding: const EdgeInsetsDirectional.only(start: 12, end: 24),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.stagePalette.sectionEdge, width: 2),
        ),
      ),
      child: Row(
        spacing: 12,
        children: [
          PressDim(
            child: FocusableTapTarget(
              key: const Key('appearance_back'),
              semanticLabel: l10n.appearanceBack,
              focusColor: context.stagePalette.focus,
              onTap: () => Navigator.maybePop(context),
              child: SizedBox.square(
                dimension: 64,
                child: Center(
                  child: SizedBox.square(
                    dimension: 32,
                    child: CustomPaint(
                      painter: _BackChevronPainter(
                        stagePalette: context.stagePalette,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          AppText(
            l10n.appearanceTitle,
            maxLines: 1,
            style: TextStyle(
              fontFamily: SurfaceTheme.displayFont,
              color: context.stagePalette.ink,
              fontSize: 36,
              fontWeight: FontWeight.w800,
            ),
          ),
          const Spacer(),
          PressDim(
            child: FocusableTapTarget(
              key: const Key('appearance_reset'),
              semanticLabel: l10n.appearanceReset,
              focusColor: context.stagePalette.focus,
              borderRadius: 12,
              onTap: () {
                unawaited(context.read<AppearanceCubit>().reset());
                unawaited(
                  context.read<HighContrastCubit>().setEnabled(value: false),
                );
              },
              child: Container(
                height: 64,
                padding: const EdgeInsets.symmetric(horizontal: 22),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: context.stagePalette.optionEdge,
                    width: 2,
                  ),
                ),
                child: AppText(
                  l10n.appearanceReset,
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: SurfaceTheme.displayFont,
                    color: context.stagePalette.inkSoft,
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The board's back chevron: `M15 5l-7 7 7 7`, 2.6 wide.
class _BackChevronPainter extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        Path()
          ..moveTo(15, 5)
          ..lineTo(8, 12)
          ..lineTo(15, 19),
        Paint()
          ..color = stagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_BackChevronPainter oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}

/// Sections side by side in equal widths, 12 apart.
class _SectionRow extends StatelessWidget {
  const new({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: AppearancePage._gap,
    children: [for (final child in children) Expanded(child: child)],
  );
}

/// Two sections over the board's three columns: [wide] spans the first two
/// and the gap between them, [narrow] is the third. Splitting the gap one part
/// to two lines both up with the rows of three.
class _WideFirstRow extends StatelessWidget {
  const new({required this.wide, required this.narrow});

  final Widget wide;
  final Widget narrow;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        flex: 2,
        child: Padding(
          padding: const EdgeInsets.only(right: AppearancePage._gap / 3),
          child: wide,
        ),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(left: AppearancePage._gap * 2 / 3),
          child: narrow,
        ),
      ),
    ],
  );
}

/// One Appearance setting: its title, an optional note under it, and its
/// options side by side. The section with the encoder's focus wears the
/// sky outline.
class AppearanceSection extends StatefulWidget {
  /// Creates an [AppearanceSection].
  const new({
    required this.title,
    required this.options,
    this.note,
    this.compact = false,
    this.fill = true,
    super.key,
  });

  /// The setting's name.
  final String title;

  /// What the setting does, in a line, or null.
  final String? note;

  /// The options.
  final List<Widget> options;

  /// Whether the section takes the board's tighter padding (the bottom
  /// rows, where four sections share the space).
  final bool compact;

  /// Whether the options stretch to fill the section's height; a section
  /// sized by its options (Track view) does not.
  final bool fill;

  @override
  State<AppearanceSection> createState() => _AppearanceSectionState();
}

class _AppearanceSectionState extends State<AppearanceSection> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final note = widget.note;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: Container(
        padding: widget.compact
            ? const EdgeInsets.symmetric(horizontal: 18, vertical: 14)
            : const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
        decoration: BoxDecoration(
          color: context.stagePalette.well,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: _focused
                ? context.stagePalette.focus
                : context.stagePalette.sectionEdge,
            width: _focused ? 3 : 2,
          ),
          boxShadow: _focused
              ? [
                  BoxShadow(
                    color: context.stagePalette.focus.withValues(alpha: 0.25),
                    spreadRadius: 3,
                  ),
                ]
              : null,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: widget.compact ? 10 : 14,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                AppText(
                  widget.title,
                  maxLines: 1,
                  style: TextStyle(
                    fontFamily: SurfaceTheme.displayFont,
                    color: context.stagePalette.ink,
                    fontSize: 26,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
                if (note != null)
                  AppText(
                    note,
                    maxLines: 2,
                    style: TextStyle(
                      fontFamily: SurfaceTheme.displayFont,
                      color: context.stagePalette.inkDim,
                      fontSize: 18,
                      height: 1.2,
                    ),
                  ),
              ],
            ),
            if (widget.fill)
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    for (final option in widget.options)
                      Expanded(child: option),
                  ],
                ),
              )
            else
              Row(
                spacing: 12,
                children: [
                  for (final option in widget.options) Expanded(child: option),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// One choice in a section: a card with an optional [preview] over its
/// [label]. The chosen one is raised, edged in white and badged with a
/// check.
class AppearanceOption extends StatelessWidget {
  /// Creates an [AppearanceOption].
  const new({
    required this.label,
    required this.chosen,
    required this.onTap,
    this.preview,
    this.roomy = false,
    this.minHeight = 60,
    super.key,
  });

  /// The option's name.
  final String label;

  /// Whether it is the current choice.
  final bool chosen;

  /// Chooses it.
  final VoidCallback onTap;

  /// What the option looks like, over its name.
  final Widget? preview;

  /// Whether the card takes the smaller check and a little more height (the
  /// colour previews that run the card's width).
  final bool roomy;

  /// The card's least height.
  final double minHeight;

  /// How long a change of choice takes to draw.
  static const Duration change = Duration(milliseconds: 160);

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final preview = this.preview;
    return PressDim(
      child: FocusableTapTarget(
        semanticLabel: label,
        selected: chosen,
        focusColor: context.stagePalette.focus,
        borderRadius: 14,
        onTap: onTap,
        child: AnimatedContainer(
          duration: still ? Duration.zero : change,
          curve: Curves.easeOut,
          constraints: BoxConstraints(minHeight: minHeight),
          decoration: BoxDecoration(
            color: chosen
                ? context.stagePalette.optionChosen
                : context.stagePalette.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: chosen
                  ? context.stagePalette.ink
                  : context.stagePalette.optionEdge,
              width: chosen ? 3 : 2,
            ),
          ),
          child: Stack(
            children: [
              Padding(
                // The check's corner is kept clear whether or not the
                // option is chosen.
                padding: roomy
                    ? const EdgeInsets.fromLTRB(16, 10, 48, 10)
                    : const EdgeInsets.fromLTRB(16, 8, 52, 8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: roomy ? 8 : 6,
                  children: [
                    ?preview,
                    // The board lets a long name wrap (`Sheet over the
                    // stage`, `One per pedal`).
                    AppText(
                      label,
                      maxLines: 2,
                      style: TextStyle(
                        fontFamily: SurfaceTheme.displayFont,
                        color: context.stagePalette.ink,
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
              SetupTickPlace(
                inset: roomy ? 10 : 12,
                labelAlone: preview == null,
                child: AnimatedOpacity(
                  opacity: chosen ? 1 : 0,
                  duration: change,
                  curve: Curves.easeOut,
                  child: AppearanceCheck(size: roomy ? 28 : 32),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The chosen option's white check badge.
class AppearanceCheck extends StatelessWidget {
  /// Creates an [AppearanceCheck].
  const new({required this.size, super.key});

  /// The badge's diameter.
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: context.stagePalette.ink,
      shape: BoxShape.circle,
    ),
    alignment: Alignment.center,
    child: SizedBox.square(
      dimension: size * 0.625,
      child: CustomPaint(
        painter: _CheckPainter(stagePalette: context.stagePalette),
      ),
    ),
  );
}

/// The board's check: `M5 12l5 5 9-10`, 3 wide.
class _CheckPainter extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        Path()
          ..moveTo(5, 12)
          ..lineTo(10, 17)
          ..lineTo(19, 7),
        Paint()
          ..color = stagePalette.ground
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_CheckPainter oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}

/// A 28 px colour bar.
class _Swatch extends StatelessWidget {
  const new({required this.colour});

  final Color colour;

  @override
  Widget build(BuildContext context) => Container(
    height: 28,
    decoration: BoxDecoration(
      color: colour,
      borderRadius: BorderRadius.circular(8),
    ),
  );
}

/// The contrast preview: a hollow bar edged thin and grey, or thick and
/// white.
class _OutlineSwatch extends StatelessWidget {
  const new({required this.high});

  final bool high;

  @override
  Widget build(BuildContext context) => Container(
    height: 28,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(8),
      border: Border.all(
        color: high
            ? context.stagePalette.ink
            : context.stagePalette.numberEdge,
        width: high ? 4 : 2,
      ),
    ),
  );
}

/// "Aa" at the size the option sets.
class _TextSample extends StatelessWidget {
  const new({required this.large});

  final bool large;

  @override
  Widget build(BuildContext context) => AppText(
    context.l10n.appearanceTextSample,
    maxLines: 1,
    // The line height counts in full, so the large sample takes the board's
    // 40 and its label stays near the one beside it.
    textHeightBehavior: const TextHeightBehavior(),
    style: TextStyle(
      fontFamily: SurfaceTheme.displayFont,
      color: context.stagePalette.ink,
      fontSize: large ? 40 : 28,
      fontWeight: FontWeight.w800,
      height: large ? 1 : 1.2,
    ),
  );
}

/// Three bars: uneven and white for full motion, level and grey for
/// reduced.
class _MotionBars extends StatelessWidget {
  const new({required this.full});

  final bool full;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 28,
    child: Row(
      spacing: 6,
      crossAxisAlignment: full
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        for (final height
            in full ? const [28.0, 18.0, 24.0] : const [22.0, 22.0, 22.0])
          Container(
            width: 10,
            height: height,
            decoration: BoxDecoration(
              color: full
                  ? context.stagePalette.ink
                  : context.stagePalette.chipEdge,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    ),
  );
}

/// The Setup-opens-as glyph: a screen with the tracks above a sheet, or a
/// screen filled.
class _SetupGlyph extends StatelessWidget {
  const new({required this.sheet});

  final bool sheet;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: SizedBox(
      width: 72,
      height: 42,
      child: CustomPaint(
        painter: _SetupGlyphPainter(
          sheet: sheet,
          stagePalette: context.stagePalette,
        ),
      ),
    ),
  );
}

class _SetupGlyphPainter extends CustomPainter {
  const new({required this.sheet, required this.stagePalette});

  final StagePalette stagePalette;

  final bool sheet;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 96, size.height / 56);
    RRect box(double x, double y, double w, double h, double r) =>
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r));
    canvas
      ..drawRRect(
        box(1, 1, 94, 54, 7),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = stagePalette.numberEdge,
      )
      ..drawRRect(
        box(4, 4, 88, 48, 5),
        Paint()..color = stagePalette.segmentEmpty,
      );
    if (sheet) {
      for (final (x, w, colour) in [
        (10.0, 17.0, stagePalette.playing),
        (31.0, 17.0, stagePalette.overdub),
        (52.0, 17.0, stagePalette.optionEdge),
        (73.0, 13.0, stagePalette.optionEdge),
      ]) {
        canvas.drawRRect(box(x, 10, w, 20, 2), Paint()..color = colour);
      }
      canvas.drawRRect(
        box(8, 30, 80, 22, 4),
        Paint()..color = stagePalette.ink,
      );
    } else {
      canvas.drawRRect(box(8, 8, 80, 44, 4), Paint()..color = stagePalette.ink);
    }
  }

  @override
  bool shouldRepaint(_SetupGlyphPainter oldDelegate) =>
      oldDelegate.sheet != sheet || oldDelegate.stagePalette != stagePalette;
}

/// Pedal colours: the set the pedals' own colours come from, kept in the
/// pedal setup with each pedal's colour. Custom opens Setup › Pedal colours,
/// where picking a colour makes the set Custom.
class _PedalColoursSection extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A setup that failed to read shows no set chosen and takes no change.
    final chosen = context.select<ControlCubit, PedalColourSet?>(
      (cubit) => cubit.state.pedalSetupUnavailable
          ? null
          : cubit.state.pedalSetup.colours.set,
    );
    return AppearanceSection(
      key: const Key('appearance_pedal_colours'),
      title: l10n.appearancePedalColours,
      note: l10n.appearancePedalColoursNote,
      compact: true,
      options: [
        for (final set in PedalColourSet.values)
          AppearanceOption(
            key: Key('appearance_pedal_colours_${set.name}'),
            label: switch (set) {
              PedalColourSet.onePerPedal =>
                l10n.appearancePedalColoursOnePerPedal,
              PedalColourSet.allWhite => l10n.appearancePedalColoursAllWhite,
              PedalColourSet.custom => l10n.appearancePedalColoursCustom,
            },
            chosen: chosen == set,
            onTap: () {
              if (set == PedalColourSet.custom) {
                unawaited(openPedalColours());
                return;
              }
              context.read<ControlCubit>().changePedalColours(
                (colours) => colours.withSet(set),
              );
            },
            roomy: set != PedalColourSet.custom,
            preview: switch (set) {
              PedalColourSet.onePerPedal => _PedalSwatches(
                colours: context.stagePalette.previewPedals,
              ),
              PedalColourSet.allWhite => _PedalSwatches(
                colours: List.filled(
                  context.stagePalette.previewPedals.length,
                  context.stagePalette.ink,
                ),
              ),
              PedalColourSet.custom => _Hint(
                text: l10n.appearancePedalColoursInPedals,
              ),
            },
          ),
      ],
    );
  }
}

/// A bar of the pedals' colours, one slot per pedal.
class _PedalSwatches extends StatelessWidget {
  const new({required this.colours});

  final List<Color> colours;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 28,
    child: Row(
      spacing: 5,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final colour in colours)
          Expanded(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colour,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
      ],
    ),
  );
}

/// A line of grey text standing in for a preview.
class _Hint extends StatelessWidget {
  const new({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    // Text size › Large can wrap it to a second line.
    constraints: const BoxConstraints(minHeight: 28),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: AppText(
        text,
        maxLines: 2,
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: context.stagePalette.inkDim,
          fontSize: 18,
        ),
      ),
    ),
  );
}

/// Four small columns under a foot mode: neutral meters with each pedal's
/// colour beside its action, or the loops' own colours, dimmed, and no
/// pedal colour.
class _FootModePreview extends StatelessWidget {
  const new({required this.pedalColours});

  final bool pedalColours;

  static const List<double> _levels = [0.66, 0.74, 0.58, 0.44];
  static const List<LooperMeterState> _states = [
    LooperMeterState.playing,
    LooperMeterState.overdubbing,
    LooperMeterState.playing,
    LooperMeterState.muted,
  ];

  @override
  Widget build(BuildContext context) {
    final looper = Theme.of(context).extension<LooperTheme>()!;
    return SizedBox(
      height: 56,
      child: Row(
        spacing: 4,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < _levels.length; i++)
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: context.stagePalette.previewTile,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 4,
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: ColoredBox(
                          color: context.stagePalette.well,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: FractionallySizedBox(
                              heightFactor: _levels[i],
                              widthFactor: 1,
                              child: Opacity(
                                opacity: pedalColours ? 1 : 0.45,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: pedalColours
                                          ? context.stagePalette.previewNeutral
                                          : [
                                              looper
                                                  .stageMeterGradient(
                                                    _states[i],
                                                  )
                                                  .top,
                                              looper
                                                  .stageMeterGradient(
                                                    _states[i],
                                                  )
                                                  .bottom,
                                            ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: 8,
                      child: Row(
                        spacing: 3,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (pedalColours)
                            Container(
                              width: 3,
                              decoration: BoxDecoration(
                                color: context.stagePalette.previewPedals[i],
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          Expanded(
                            child: FractionallySizedBox(
                              alignment: AlignmentDirectional.centerStart,
                              widthFactor: 0.7,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  color: context.stagePalette.inkSoft,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
