import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/power_off/power_goodbye.dart';
import 'package:segno/appliance/software_brightness.dart';
import 'package:segno/appliance/visible_area_fit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/readout_face/readout_face.dart';

/// The root widget of the readout window: the readout's face
/// ([ReadoutFace]), the view that is on or what takes it over, over the
/// frames and readouts pushed from the main window. Full-bleed, because the
/// 7" panel is a panel, not a window.
class WaveformWindowApp extends StatelessWidget {
  /// Creates a [WaveformWindowApp] rendering [frame].
  const new({
    required this.frame,
    required this.readout,
    this.view = ReadoutView.selectedTrack,
    this.onActivity = _noActivity,
    this.onView,
    this.footModeChanged = false,
    this.highContrast = false,
    super.key,
  });

  /// Default [onActivity]: drops the touch, for hosts that wire nothing.
  static void _noActivity() {}

  /// The latest waveform frame, updated as the main window pushes new data.
  final ValueListenable<WaveformFrame> frame;

  /// The latest performance readout, pushed only when it changes.
  final ValueListenable<PerformanceReadout> readout;

  /// The view that is on.
  final ReadoutView view;

  /// Called when a player touches the readout; the readout screen sends it to
  /// the main screen over the screen link.
  final VoidCallback onActivity;

  /// Called with the view a finger settled on; null takes no swipe.
  final ValueChanged<ReadoutView>? onView;

  /// Whether the foot mode just changed, which shows its pedals for 2 s.
  final bool footModeChanged;

  /// Whether the high-contrast colours are on.
  final bool highContrast;

  @override
  Widget build(BuildContext context) {
    // Real localization delegates, not a one-off `lookupAppLocalizations`
    // against the platform locale: the readout has real copy in it, and a
    // second engine is still an app.
    // A touch on the Track display is activity: it wakes an idle-dimmed
    // console. The waking touch swipes nothing.
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => onActivity(),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.readoutFor(highContrast: highContrast),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // Inside the part of the panel the metal leaves visible.
        builder: (context, child) => ValueListenableBuilder(
          valueListenable: readout,
          builder: (context, readoutData, child) =>
              VisibleAreaFit(area: readoutData.visibleArea, child: child),
          child: AppTextDefaults(child: child ?? const SizedBox.shrink()),
        ),
        // The Scaffold supplies the Material ancestor: without it the
        // readout renders bare, in the unthemed fallback style (yellow
        // double-underlined text) once seen live on the appliance's 7".
        home: Scaffold(
          body: ValueListenableBuilder<PerformanceReadout>(
            valueListenable: readout,
            builder: (context, readoutData, _) {
              // Dimmed as its panel is set when the panel cannot dim itself.
              // The power faces draw above the dim, as the main screen's do,
              // so idle dim never hides them. Always the Stack: moving the
              // face in and out of one would remount it as power-off begins.
              return Stack(
                fit: StackFit.expand,
                children: [
                  SoftwareBrightness(
                    brightness: readoutData.brightness,
                    child: ReadoutFace(
                      readout: readoutData,
                      frame: frame,
                      view: view,
                      onView: readoutData.dimmed ? null : onView,
                      footModeChanged: footModeChanged,
                    ),
                  ),
                  ReadoutGoodbyeFace(readout: readoutData),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
