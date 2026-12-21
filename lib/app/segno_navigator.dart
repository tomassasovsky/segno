import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/audio_setup/view/device_page.dart';
import 'package:segno/control/view/midi_controls/midi_controls_page.dart';
import 'package:segno/control/view/pedal_colours/pedal_colours_page.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_page.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_page.dart';
import 'package:segno/looper/view/fx/fx_pedal_assignments_page.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/settings/appearance/view/appearance_page.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/theme/page_transitions.dart';

/// The root navigator key, so settings can be opened from outside the widget
/// tree (e.g. the macOS system menu bar) as well as from in-app gestures.
final GlobalKey<NavigatorState> segnoNavigatorKey = GlobalKey<NavigatorState>();

/// Route name for the Settings page (the ten destinations).
const String segnoSettingsRouteName = 'segno/settings';

/// Route name for the Loop settings pages.
const String segnoLoopSettingsRouteName = 'segno/loop-settings';

/// Route name for the Audio routing pages.
const String segnoAudioRoutingRouteName = 'segno/audio-routing';

/// Route name for Sound.
const String segnoSoundRouteName = 'segno/sound';

/// Route name for the FX page's pedal assignments.
const String segnoFxPedalAssignmentsRouteName = 'segno/fx/pedal-assignments';

/// Route name for the Pedals setup page.
const String segnoPedalSetupRouteName = 'segno/pedal-setup';

/// Route name for MIDI controls and Learn.
const String segnoMidiControlsRouteName = 'segno/midi-controls';

/// Route name for the Library.
const String segnoLibraryRouteName = 'segno/library';

/// Pushes the Library route onto the root navigator, once.
Future<void> openLibrary() => _pushOnce(
  segnoLibraryRouteName,
  () =>
      (_) => const LibraryPage(),
);

/// Route name for the Device settings page.
const String segnoDeviceSettingsRouteName = 'segno/settings/device';

/// Route name for the Network settings page.
const String segnoNetworkSettingsRouteName = 'segno/settings/network';

/// Route name for the Displays settings page.
const String segnoDisplaySettingsRouteName = 'segno/settings/displays';

/// Route name for the Setup › Appearance page (SEG-229).
const String segnoAppearanceRouteName = 'segno/settings/appearance';

/// Route name for the Setup › Pedal colours page (SEG-231).
const String segnoPedalColoursRouteName = 'segno/settings/pedal-colours';

/// Route name for the Storage settings page.
const String segnoStorageSettingsRouteName = 'segno/settings/storage';

/// Route name for the Updates settings page.
const String segnoUpdateSettingsRouteName = 'segno/settings/updates';

/// Route name for the About page, opened from Updates.
const String segnoAboutSettingsRouteName = 'segno/settings/about';

/// Route name for the Controller firmware page, opened from About.
const String segnoControllerFirmwareRouteName =
    'segno/settings/about/controller';

/// The names of the routes [_pushOnce] currently has on the stack.
final Set<String> _openRoutes = {};

/// Reads the factory catalogue the add sheet offers, once per process:
/// true when it is read. A catalogue that fails to load opens nothing.
Future<bool> _catalogueRead() async {
  final context = segnoNavigatorKey.currentContext;
  if (context == null) return true;
  final catalogue = context.read<FxCatalogueCubit>()..load();
  final read = catalogue.state.status == FxCatalogueStatus.loading
      ? await catalogue.stream.firstWhere(
          (state) => state.status != FxCatalogueStatus.loading,
        )
      : catalogue.state;
  return read.status == FxCatalogueStatus.loaded;
}

/// Pushes Sound (SEG-233): every source, its effects and its outputs on one
/// page. Guarded against stacking duplicates like the routes below.
Future<void> openSound() => _pushOnce(
  segnoSoundRouteName,
  () async => await _catalogueRead() ? (_) => const SoundPage() : null,
);

/// Opens the edit panel over the stage on [destination]'s chain (SEG-233),
/// with the add sheet over it when [add]: every chain is edited there, so a
/// page above the stage closes first and the loops come back into view.
Future<void> openFx({
  required FxDestination destination,
  bool add = false,
}) async {
  if (!await _catalogueRead()) return;
  final navigator = segnoNavigatorKey.currentState;
  final context = segnoNavigatorKey.currentContext;
  if (navigator == null || context == null || !context.mounted) return;
  navigator.popUntil((route) => route.isFirst);
  context.read<StageEditCubit>().open(destination, add: add);
}

/// Opens the backing panel over the stage (SEG-232): the band's backing
/// pill, the stage menu's Backing track and the Sound view's row all come
/// here, so there is one panel. The pages above the stage close first.
Future<void> openBackingPanel() async {
  segnoNavigatorKey.currentState?.popUntil((route) => route.isFirst);
  StageBackingPanelHost.show();
}

/// Pushes the page [page] builds onto the root navigator under [name], once:
/// a second call while that route is on the stack does nothing, so rapid
/// triggers (a tap, a key and a menu item in one frame) cannot stack
/// duplicates. [page] may load what the page needs first, and answers null
/// when that fails and nothing opens; the guard is held from the call, so a
/// load in flight also counts as open.
Future<void> _pushOnce(
  String name,
  FutureOr<WidgetBuilder?> Function() page,
) async {
  final navigator = segnoNavigatorKey.currentState;
  if (navigator == null || !_openRoutes.add(name)) return;
  try {
    final builder = await page();
    if (builder == null || segnoNavigatorKey.currentState == null) return;
    await navigator.push(
      desktopPageRoute<void>(builder, settings: RouteSettings(name: name)),
    );
  } finally {
    _openRoutes.remove(name);
  }
}

/// Pushes Pedals in FX mode (`FxPedals`): what each footswitch turns on or
/// off in FX mode.
Future<void> openFxPedalAssignments() => _pushOnce(
  segnoFxPedalAssignmentsRouteName,
  () =>
      (_) => const FxPedalAssignmentsPage(),
);

/// Pushes the Audio routing route (the accepted input and output setup
/// tasks) onto the root navigator, opened on [initial], or on Instruments
/// when [instruments] is set (the stage menu's Instruments, SEG-228);
/// guarded against stacking duplicates like [openLoopSettings].
Future<void> openAudioRouting({
  AudioRoutingTab initial = AudioRoutingTab.setup,
  bool instruments = false,
}) => _pushOnce(
  segnoAudioRoutingRouteName,
  () =>
      (_) => AudioRoutingPage(initial: initial, instruments: instruments),
);

/// Pushes the Pedals setup route (the accepted Layout A) onto the root
/// navigator; guarded against stacking duplicates like [openLoopSettings].
Future<void> openPedalSetup({VoidCallback? onStage}) => _pushOnce(
  segnoPedalSetupRouteName,
  () =>
      (_) => PedalSetupPage(onStage: onStage),
);

/// Opens the shared MIDI assignment editor without stacking duplicate routes.
Future<void> openMidiControls({VoidCallback? onStage}) => _pushOnce(
  segnoMidiControlsRouteName,
  () =>
      (_) => MidiControlsPage(onStage: onStage),
);

/// The Loop settings tab the player last had open, where the next visit
/// opens when no tab is asked for. Kept for the run, not saved.
LoopSettingsTab _loopSettingsTab = LoopSettingsTab.mode;

/// Pushes the Loop settings route (four tabs, #1659) onto the root
/// navigator, opened on [initial] or else the tab last open; guarded against
/// stacking duplicates like [openSegnoSettings].
Future<void> openLoopSettings({
  LoopSettingsTab? initial,
  VoidCallback? onStage,
}) => _pushOnce(segnoLoopSettingsRouteName, () {
  final tab = _loopSettingsTab = initial ?? _loopSettingsTab;
  return (_) => LoopSettingsPage(
    initial: tab,
    onTab: (tab) => _loopSettingsTab = tab,
    onStage: onStage,
  );
});

/// Pushes the Device settings page: the audio interface, its rate, buffer and
/// latency, and what recording keeps in memory.
///
/// Where every "the audio stopped" notice leads, because it is the page whose
/// device chooser can start the engine again.
Future<void> openDeviceSettings() => _pushOnce(
  segnoDeviceSettingsRouteName,
  () =>
      (_) => const DevicePage(),
);

/// Pushes the Network settings page.
Future<void> openNetworkSettings() => _pushOnce(
  segnoNetworkSettingsRouteName,
  () =>
      (_) => const NetworkSettingsPage(),
);

/// Pushes the Displays settings page.
Future<void> openDisplaySettings() => _pushOnce(
  segnoDisplaySettingsRouteName,
  () =>
      (_) => const DisplaysSettingsPage(),
);

/// Pushes Setup › Appearance.
Future<void> openAppearance() => _pushOnce(
  segnoAppearanceRouteName,
  () =>
      (_) => const AppearancePage(),
);

/// Pushes Setup › Pedal colours.
Future<void> openPedalColours() => _pushOnce(
  segnoPedalColoursRouteName,
  () =>
      (_) => const PedalColoursPage(),
);

/// Pushes the Storage settings page.
Future<void> openStorageSettings() => _pushOnce(
  segnoStorageSettingsRouteName,
  () =>
      (_) => const StorageSettingsPage(),
);

/// Pushes the Updates settings page.
Future<void> openUpdateSettings() => _pushOnce(
  segnoUpdateSettingsRouteName,
  () =>
      (_) => const UpdatesSettingsPage(),
);

/// Pushes the About page.
Future<void> openAboutSettings() => _pushOnce(
  segnoAboutSettingsRouteName,
  () =>
      (_) => const AboutSettingsPage(),
);

/// Pushes the Controller firmware page.
Future<void> openControllerFirmware() => _pushOnce(
  segnoControllerFirmwareRouteName,
  () =>
      (_) => const ControllerFirmwarePage(),
);

/// Shows the Updates page: back down to it when it is already under the
/// current page (About and Controller firmware are opened from it), pushed
/// otherwise.
///
/// Pushing a second Updates is what [openUpdateSettings] refuses, so a page
/// above it that leads to it has to go back instead.
Future<void> showUpdateSettings() async {
  final navigator = segnoNavigatorKey.currentState;
  if (navigator == null) return;
  if (isSegnoUpdatesSettingsOpen) {
    navigator.popUntil(ModalRoute.withName(segnoUpdateSettingsRouteName));
    return;
  }
  await openUpdateSettings();
}

/// Resets the open-route guard.
///
/// The guard is module-level and only released when a route pops, so a
/// widget test that leaves a route open wedges it for every later test in the
/// file: the open call then returns early and the page never appears. The
/// remembered Loop settings tab goes back to Loop mode for the same reason.
@visibleForTesting
void resetSegnoNavigatorForTest() {
  _openRoutes.clear();
  _loopSettingsTab = LoopSettingsTab.mode;
}

/// Whether the Updates page is on screen (skip the update message).
bool get isSegnoUpdatesSettingsOpen =>
    _openRoutes.contains(segnoUpdateSettingsRouteName);

/// Pushes the Settings page, the ten destinations, onto the root navigator,
/// guarding against stacking duplicates from rapid triggers (the header
/// icon, a key and a menu item in one frame).
Future<void> openSegnoSettings() => _pushOnce(
  segnoSettingsRouteName,
  () =>
      (_) => const SettingsHomePage(),
);
