import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/view/instruments_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_tabs.dart';
import 'package:segno/looper/view/audio_routing/input_setup_tab.dart';
import 'package:segno/looper/view/audio_routing/output_routing_tab.dart';
import 'package:segno/looper/view/audio_routing/output_setup_tab.dart';
import 'package:segno/looper/view/audio_routing/recording_inputs_tab.dart';
import 'package:segno/looper/view/audio_routing/routing_names_page.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// Which Audio routing task the page is showing.
///
/// The pen draws these as four pills in one nav row rather than as separate
/// routes, so they are page state, not navigator state: switching tasks keeps
/// the route and its Back button pointing at Settings.
enum AudioRoutingTab {
  /// Input setup: pick an input, pair it or not, place it and trim it.
  setup,

  /// Recording inputs: pick a track, then the inputs it records.
  record,

  /// Output routing: pick a source, then the destinations it reaches.
  outputs,

  /// Output setup: each destination's level, mute, format and balance.
  outputSetup,
}

/// The Audio routing route (accepted design, slice 3c): the pen's
/// `21 Audio routing` section, four tasks behind one frame.
class AudioRoutingPage extends StatefulWidget {
  /// Creates an [AudioRoutingPage] opened on [initial].
  const new({
    this.initial = AudioRoutingTab.setup,
    this.instruments = false,
    super.key,
  });

  /// The task the page opens on.
  final AudioRoutingTab initial;

  /// Whether the page opens on Instruments, over [initial].
  final bool instruments;

  @override
  State<AudioRoutingPage> createState() => _AudioRoutingPageState();
}

class _AudioRoutingPageState extends State<AudioRoutingPage> {
  late AudioRoutingTab _tab = widget.initial;

  /// The names list being shown over the tasks, or null for the tasks.
  ///
  /// A page state rather than a route, like the tasks themselves: the pen
  /// draws it behind the same frame, and its Back button goes back to the
  /// task it was opened from rather than out to Settings.
  RoutingNames? _names;

  /// Whether the Instruments page is shown over the tasks: a page state
  /// like the names list, so its Back returns to the task it came from.
  late bool _instruments = widget.instruments;

  void _openTab(AudioRoutingTab tab) => setState(() {
    _instruments = false;
    _tab = tab;
  });

  /// Which side the header action names, given the task in view.
  RoutingNames get _side => switch (_tab) {
    AudioRoutingTab.setup || AudioRoutingTab.record => RoutingNames.inputs,
    AudioRoutingTab.outputs ||
    AudioRoutingTab.outputSetup => RoutingNames.outputs,
  };

  void _back() {
    if (_instruments) {
      setState(() => _instruments = false);
      return;
    }
    if (_names != null) {
      setState(() => _names = null);
      return;
    }
    Navigator.maybePop(context);
  }

  void _stage() => Navigator.popUntil(context, (route) => route.isFirst);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // [LoopSettingsFrame] lays itself out on the pen canvas, and positions
    // its children in its content box under the top bar — so every `top`
    // below is the pen's screen y minus the 96 px top bar.
    final names = _names;
    // Instruments need their settings, which a build without instruments
    // (and a test that gives none) does not provide.
    final instruments = context.read<InstrumentSettings?>() != null;
    return Scaffold(
      body: LoopSettingsFrame(
        crumb: _instruments
            ? l10n.settingsCrumb(l10n.routingTitle)
            : l10n.loopSettingsCrumb,
        title: _instruments
            ? l10n.instrumentsTitle
            : switch (names) {
                null => l10n.routingTitle,
                RoutingNames.inputs => l10n.routingInputNames,
                RoutingNames.outputs => l10n.routingOutputNames,
              },
        // The Instruments page puts its strip in the title row.
        titleRight: _instruments ? 1856 - 250 : 0,
        onBack: _back,
        onStage: _stage,
        children: _instruments
            ? [
                Positioned.fill(
                  child: InstrumentsPage(
                    onOutputs: () => _openTab(AudioRoutingTab.outputs),
                    onRecordingInputs: () => _openTab(AudioRoutingTab.record),
                  ),
                ),
              ]
            : names != null
            ? [RoutingNamesList(side: names)]
            : [
                Positioned(
                  left: 0,
                  top: 132,
                  child: AudioRoutingTabBar(
                    selected: _tab,
                    onSelected: (tab) => setState(() => _tab = tab),
                  ),
                ),
                Positioned(
                  // The pen's header action, right-aligned with the task row.
                  right: 0,
                  top: 32,
                  child: LoopOutlinedButton(
                    key: const Key('routing_names_action'),
                    width: _side == RoutingNames.inputs ? 182 : 201,
                    label: _side == RoutingNames.inputs
                        ? l10n.routingInputNames
                        : l10n.routingOutputNames,
                    onTap: () => setState(() => _names = _side),
                  ),
                ),
                if (instruments)
                  Positioned(
                    // The quiet Instruments action, beside the names.
                    right:
                        (_side == RoutingNames.inputs ? 182 : 201) +
                        context.spacing.md,
                    top: 32,
                    child: LoopOutlinedButton(
                      key: const Key('routing_instruments_action'),
                      width: 170,
                      fitLabel: true,
                      label: l10n.instrumentsTitle,
                      onTap: () => setState(() => _instruments = true),
                    ),
                  ),
                Positioned.fill(
                  child: KeyedSubtree(
                    key: ValueKey(_tab),
                    child: switch (_tab) {
                      AudioRoutingTab.setup => const InputSetupTab(),
                      AudioRoutingTab.record => const RecordingInputsTab(),
                      AudioRoutingTab.outputs => const OutputRoutingTab(),
                      AudioRoutingTab.outputSetup => const OutputSetupTab(),
                    },
                  ),
                ),
              ],
      ),
    );
  }
}
