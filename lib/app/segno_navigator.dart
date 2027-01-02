import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/audio_setup/view/device_page.dart';
import 'package:segno/audio_setup/view/input_setup_page.dart';
import 'package:segno/audio_setup/view/output_setup_page.dart';
import 'package:segno/common/board_page_route.dart';
import 'package:segno/companion/view/companion_settings_page.dart';
import 'package:segno/control/binding/pedal_binding.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/custom_setup/custom_setup_page.dart';
import 'package:segno/control/view/external_pedals/external_pedals_page.dart';
import 'package:segno/control/view/midi_controls/midi_controls_page.dart';
import 'package:segno/control/view/midi_sync/midi_sync_page.dart';
import 'package:segno/control/view/pedal_colours/pedal_colours_page.dart';
import 'package:segno/control/view/pedal_lights/pedal_lights_page.dart';
import 'package:segno/control/view/pedal_setup/pedal_setup_page.dart';
import 'package:segno/instruments/view/instruments_page.dart';
import 'package:segno/library/view/library_page.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/fx/fx_pedal_assignments_page.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/sound/sound_page.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/looper/view/stage_top_bar.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/settings/appearance/view/appearance_page.dart';
import 'package:segno/settings/settings.dart';
import 'package:segno/settings/view/setup_sheet.dart';
import 'package:segno/theme/page_transitions.dart';
import 'package:settings_repository/settings_repository.dart';

/// The root navigator key, so settings can be opened from outside the widget
/// tree (e.g. the macOS system menu bar) as well as from in-app gestures.
final GlobalKey<NavigatorState> segnoNavigatorKey = GlobalKey<NavigatorState>();

/// What is over the stage on the root navigator: pages, sheets and dialogs,
/// however they were opened. Notifies when that changes, so a message that
/// waits for the stage hears it come back.
class SegnoRouteStack extends NavigatorObserver with ChangeNotifier {
  final List<Route<dynamic>> _stack = [];

  /// Whether the message bar cannot be read or pressed: something without a
  /// bar of its own is on top. The Library draws one.
  bool get coversMessageBar =>
      _stack.length > 1 && _stack.last.settings.name != segnoLibraryRouteName;

  /// Whether the Library is open, whatever is over it.
  bool get hasLibrary =>
      _stack.any((route) => route.settings.name == segnoLibraryRouteName);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    // The first route of a navigator: whatever an earlier one held is gone.
    if (previousRoute == null) _stack.clear();
    _stack.add(route);
    notifyListeners();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      didRemove(route, previousRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
    notifyListeners();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final at = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (at < 0 || newRoute == null) return;
    _stack[at] = newRoute;
    notifyListeners();
  }
}

/// The root navigator's [SegnoRouteStack].
final SegnoRouteStack segnoRouteStack = SegnoRouteStack()
  ..addListener(_sayWaiting);

/// Route name for the Setup home (the ten categories).
const String segnoSettingsRouteName = 'segno/settings';

/// Route name for the Loop settings pages.
const String segnoLoopSettingsRouteName = 'segno/loop-settings';

/// Route name for Instruments.
const String segnoInstrumentsRouteName = 'segno/instruments';

/// Route name for Sound.
const String segnoSoundRouteName = 'segno/sound';

/// Route name for the FX page's pedal assignments.
const String segnoFxPedalAssignmentsRouteName = 'segno/fx/pedal-assignments';

/// Route name for the Pedals setup page.
const String segnoPedalSetupRouteName = 'segno/pedal-setup';

/// Route name for External pedals, the two CTRL jacks (SEG-238).
const String segnoExternalPedalsRouteName = 'segno/external-pedals';

/// Route name for Custom setup (SEG-238).
const String segnoCustomSetupRouteName = 'segno/custom-setup';

/// Route name for MIDI controls and Learn.
const String segnoMidiControlsRouteName = 'segno/midi-controls';

/// Route name for MIDI › Clock & sync.
const String segnoMidiSyncRouteName = 'segno/midi-sync';

/// Route name for the Library.
const String segnoLibraryRouteName = 'segno/library';

/// The recording the last Library opened is asked to show, by its directory;
/// it clears it as it takes it. Each Library has its own, so one that is
/// closing does not take what the next is asked for.
ValueNotifier<String?> _libraryRecording = ValueNotifier(null);

/// Pushes the Library route onto the root navigator, once. With [recording],
/// a take's directory, it shows that one selected in Audio; a Library that is
/// already open shows it too.
Future<void> openLibrary({String? recording}) {
  if (!_openRoutes.contains(segnoLibraryRouteName)) {
    _libraryRecording = ValueNotifier(recording);
  } else if (recording != null) {
    segnoNavigatorKey.currentState?.popUntil(
      (route) => route.isFirst || route.settings.name == segnoLibraryRouteName,
    );
    _libraryRecording.value = recording;
  }
  final asked = _libraryRecording;
  return _pushOnce(
    segnoLibraryRouteName,
    () =>
        (_) => LibraryPage(recording: asked),
  );
}

/// Route name for the Device settings page.
const String segnoDeviceSettingsRouteName = 'segno/settings/device';

/// Route name for Input setup, under Inputs and outputs.
const String segnoInputSetupRouteName = 'segno/settings/device/inputs';

/// Route name for Output setup, under Inputs and outputs.
const String segnoOutputSetupRouteName = 'segno/settings/device/outputs';

/// Route name for the Network settings page.
const String segnoNetworkSettingsRouteName = 'segno/settings/network';

/// Route name for Phones and tablets, under Network (SEG-295).
const String segnoCompanionSettingsRouteName =
    'segno/settings/network/companion';

/// Route name for the Displays settings page.
const String segnoDisplaySettingsRouteName = 'segno/settings/displays';

/// Route name for the Setup › Appearance page (SEG-229).
const String segnoAppearanceRouteName = 'segno/settings/appearance';

/// Route name for the Setup › Pedal colours page (SEG-231).
const String segnoPedalColoursRouteName = 'segno/settings/pedal-colours';

/// Route name for the Setup › Pedal lights page (SEG-244).
const String segnoPedalLightsRouteName = 'segno/settings/pedal-lights';

/// Route name for the Storage settings page.
const String segnoStorageSettingsRouteName = 'segno/settings/storage';

/// Route name for the Updates settings page.
const String segnoUpdateSettingsRouteName = 'segno/settings/updates';

/// Route name for Setup › My sounds.
const String segnoSoundsSettingsRouteName = 'segno/settings/sounds';

/// Route name for the About page, opened from Updates.
const String segnoAboutSettingsRouteName = 'segno/settings/about';

/// Route name for Install from USB, opened from Updates.
const String segnoUsbUpdateRouteName = 'segno/settings/updates/usb';

/// Route name for the Controller firmware page, opened from Updates.
const String segnoControllerFirmwareRouteName =
    'segno/settings/about/controller';

/// The names of the routes [_pushOnce] currently has on the stack.
final Set<String> _openRoutes = {};

/// Reads the factory catalogue the add sheet offers, once per process:
/// true when it is read and what was on top when it was asked for still is.
/// A player who has moved on meanwhile is left alone. When it cannot be read
/// a warning says so, with Try again, which runs [open], the call that asked.
Future<bool> _catalogueRead(Future<void> Function() open) async {
  final context = segnoNavigatorKey.currentContext;
  if (context == null) return true;
  final asked = _topRoute();
  final catalogue = context.read<FxCatalogueCubit>()..load();
  final read = catalogue.state.status == FxCatalogueStatus.loading
      ? await catalogue.stream.firstWhere(
          (state) => state.status != FxCatalogueStatus.loading,
        )
      : catalogue.state;
  if (!context.mounted || _topRoute() != asked) return false;
  final notices = context.read<NoticesCubit>();
  _catalogueNotice = null;
  if (read.status == FxCatalogueStatus.loaded) {
    notices.clear(AppNoticeId.fxCatalogue);
    return true;
  }
  void say() {
    if (notices.isClosed ||
        catalogue.state.status != FxCatalogueStatus.failed) {
      return;
    }
    notices.show(fxCatalogueFailedNotice(() => unawaited(open())));
  }

  if (segnoRouteStack.coversMessageBar) {
    _catalogueNotice = say;
  } else {
    say();
  }
  return false;
}

/// The message of a failed catalogue read that waits for the message bar: a
/// failure closes no page. The rows that lead to the effects and to Sound
/// say it in the meantime.
void Function()? _catalogueNotice;

/// Says what waited, once nothing covers the message bar.
void _sayWaiting() {
  if (segnoRouteStack.coversMessageBar) return;
  final say = _catalogueNotice;
  _catalogueNotice = null;
  say?.call();
}

/// Pushes Sound (SEG-248), open on the board of [item], or of the selected
/// track. Guarded against stacking duplicates
/// like the routes below.
Future<void> openSound({FxDestination? item}) async {
  if (!await _catalogueRead(() => openSound(item: item))) return;
  await _pushOnce(
    segnoSoundRouteName,
    () =>
        (_) => SoundPage(initial: item),
  );
}

/// Opens the edit panel over the stage on [destination]'s chain (SEG-233),
/// with the add sheet over it when [add]: every chain is edited there, so a
/// page above the stage closes first and the loops come back into view.
Future<void> openFx({
  required FxDestination destination,
  bool add = false,
}) async {
  if (!await _catalogueRead(() => openFx(destination: destination, add: add))) {
    return;
  }
  await _overStage(
    () => segnoNavigatorKey.currentContext?.read<StageEditCubit>().open(
      destination,
      add: add,
    ),
  );
}

/// Opens the backing panel over the stage (SEG-232): the band's backing
/// pill and the stage menu's Backing track both come
/// here, so there is one panel. The pages above the stage close first.
void openBackingPanel() => unawaited(_overStage(StageBackingPanelHost.show));

/// Opens the tempo panel over the stage, as a tap on the band's tempo does.
/// The pages above the stage close first.
void openTempoPanel() => unawaited(_overStage(StageTempoPanelHost.show));

/// What is on top of the root navigator: the stage's own route while nothing
/// is over it. Asked of the navigator itself, so it is never out of date.
Route<dynamic>? _topRoute() {
  Route<dynamic>? top;
  // True for the first route seen, so nothing is popped.
  segnoNavigatorKey.currentState?.popUntil((route) {
    top = route;
    return true;
  });
  return top;
}

/// Whether [page] is gone, now or at the next change over the stage.
Future<bool> _leaves(Route<dynamic> page) async {
  if (!page.isActive) return true;
  final left = Completer<bool>();
  void changed() {
    segnoRouteStack.removeListener(changed);
    left.complete(!page.isActive);
  }

  segnoRouteStack.addListener(changed);
  return await left.future;
}

/// Runs [open] once the pages above the stage are closed. A page with changes
/// it has not saved asks about them first (`LeaveGuard`), and [open] runs only
/// if the player leaves it.
Future<void> _overStage(VoidCallback open) async {
  while (true) {
    final navigator = segnoNavigatorKey.currentState;
    final page = _topRoute();
    if (navigator == null || page == null || page.isFirst) break;
    if (page.popDisposition != RoutePopDisposition.doNotPop) {
      navigator.pop();
      continue;
    }
    await navigator.maybePop();
    final question = _topRoute();
    if (question == null || question == page) return;
    if (await question.popped == null) return;
    if (!await _leaves(page)) return;
  }
  open();
}

/// Pushes the page [page] builds onto the root navigator under [name], once:
/// a second call while that route is on the stack does nothing, so rapid
/// triggers (a tap, a key and a menu item in one frame) cannot stack
/// duplicates. [page] may load what the page needs first; the guard is held
/// from the call, so a load in flight also counts as open. A [board] page
/// opens with the redesign's own transition.
Future<void> _pushOnce(
  String name,
  FutureOr<WidgetBuilder> Function() page, {
  bool board = false,
}) async {
  final navigator = segnoNavigatorKey.currentState;
  if (navigator == null || !_openRoutes.add(name)) return;
  try {
    final builder = await page();
    if (segnoNavigatorKey.currentState == null) return;
    final settings = RouteSettings(name: name);
    await navigator.push(
      _opensAsSheet(name)
          ? setupSheetRoute<void>(
              builder,
              // The first Setup page slides the sheet up; the rest change
              // inside it.
              first: !_openRoutes.any(
                (open) => open != name && _setupRoutes.contains(open),
              ),
              settings: settings,
            )
          : board
          ? BoardPageRoute<void>(builder: builder, settings: settings)
          : desktopPageRoute<void>(builder, settings: settings),
    );
  } finally {
    _openRoutes.remove(name);
  }
}

/// The Setup home and the pages it leads to: what Appearance › Setup opens
/// as puts in a sheet over the stage or across the whole screen.
const Set<String> _setupRoutes = {
  segnoSettingsRouteName,
  segnoLoopSettingsRouteName,
  segnoPedalSetupRouteName,
  segnoMidiControlsRouteName,
  segnoMidiSyncRouteName,
  segnoDeviceSettingsRouteName,
  segnoInputSetupRouteName,
  segnoOutputSetupRouteName,
  segnoNetworkSettingsRouteName,
  segnoCompanionSettingsRouteName,
  segnoDisplaySettingsRouteName,
  segnoAppearanceRouteName,
  segnoPedalColoursRouteName,
  segnoPedalLightsRouteName,
  segnoStorageSettingsRouteName,
  segnoUpdateSettingsRouteName,
  segnoSoundsSettingsRouteName,
  segnoAboutSettingsRouteName,
  segnoUsbUpdateRouteName,
  segnoControllerFirmwareRouteName,
};

/// Whether the route [name] opens in a sheet: a Setup route while the sheet
/// is enabled and Appearance says Setup opens as a sheet.
bool _opensAsSheet(String name) {
  if (!setupSheetEnabled || !_setupRoutes.contains(name)) return false;
  // Read as optional: a test that mounts a page without the app's providers
  // gets the full screen.
  final appearance = segnoNavigatorKey.currentContext
      ?.read<AppearanceCubit?>()
      ?.state;
  return appearance?.setupOpensAs == SetupOpensAs.sheet;
}

/// Pushes Pedals in FX mode (`FxPedals`): what each footswitch turns on or
/// off in FX mode.
Future<void> openFxPedalAssignments() => _pushOnce(
  segnoFxPedalAssignmentsRouteName,
  () =>
      (_) => const FxPedalAssignmentsPage(),
);

/// Pushes Instruments onto the root navigator; guarded against stacking
/// duplicates like [openLoopSettings].
Future<void> openInstruments() => _pushOnce(
  segnoInstrumentsRouteName,
  () =>
      (_) => const InstrumentsPage(),
);

/// Pushes the Pedals setup route (the accepted Layout A) onto the root
/// navigator; guarded against stacking duplicates like [openLoopSettings].
Future<void> openPedalSetup() => _pushOnce(
  segnoPedalSetupRouteName,
  () =>
      (_) => const PedalSetupPage(),
);

/// Waits for the stored pedal setup, so a page that edits a part of it never
/// starts from the defaults. A setup that cannot be read is said on the page.
Future<void> _pedalSetupRead() async {
  try {
    await segnoNavigatorKey.currentContext?.read<ControlCubit>().load();
  } on Object {
    // The page opens and its Save reports the failure.
  }
}

/// Pushes External pedals with [jack]'s block ringed: the jack rows of
/// Pedals, the Played by rows of a CTRL jack, and the notice of a new pedal,
/// which starts teaching it at once ([teach]).
Future<void> openExternalPedals({PedalCtrlJack? jack, bool teach = false}) =>
    _pushOnce(segnoExternalPedalsRouteName, board: true, () async {
      await _pedalSetupRead();
      return (_) => ExternalPedalsPage(focus: jack, teach: teach);
    });

/// Whether External pedals is open, where a pedal plugged in shows already.
bool get isSegnoExternalPedalsOpen =>
    _openRoutes.contains(segnoExternalPedalsRouteName);

/// Pushes Custom setup on [button] in [bank]. [custom] are the assignments to
/// start from in place of the saved ones, and [onSaved] is told once the page
/// has saved.
Future<void> openCustomSetup({
  PedalButton button = PedalButton.recPlay,
  int bank = 0,
  Map<PedalBindingKey, ControlGesturePair>? custom,
  VoidCallback? onSaved,
}) => _pushOnce(segnoCustomSetupRouteName, board: true, () async {
  await _pedalSetupRead();
  return (_) => CustomSetupPage(
    button: button,
    bank: bank,
    custom: custom,
    onSaved: onSaved,
  );
});

/// Opens Setup > MIDI, the shared MIDI assignment editor, without stacking
/// duplicate routes.
Future<void> openMidiControls() => _pushOnce(
  segnoMidiControlsRouteName,
  () =>
      (_) => const MidiControlsPage(),
);

/// Opens Setup > MIDI > Clock & sync.
Future<void> openMidiSync() => _pushOnce(
  segnoMidiSyncRouteName,
  () =>
      (_) => const MidiSyncPage(),
);

/// Pushes Setup > Loop onto the root navigator with the encoder on
/// [initial]; guarded against stacking duplicates like [openSegnoSettings].
Future<void> openLoopSettings({LoopSettingsTab? initial}) => _pushOnce(
  segnoLoopSettingsRouteName,
  () =>
      (_) => LoopSettingsPage(initial: initial ?? LoopSettingsTab.mode),
);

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

/// Pushes Input setup, under Inputs and outputs.
Future<void> openInputSetup() => _pushOnce(
  segnoInputSetupRouteName,
  () =>
      (_) => const InputSetupPage(),
);

/// Pushes Output setup, under Inputs and outputs.
Future<void> openOutputSetup() => _pushOnce(
  segnoOutputSetupRouteName,
  () =>
      (_) => const OutputSetupPage(),
);

/// Pushes the Network settings page.
Future<void> openNetworkSettings() => _pushOnce(
  segnoNetworkSettingsRouteName,
  () =>
      (_) => const NetworkSettingsPage(),
);

/// Pushes Phones and tablets, under Network.
Future<void> openCompanionSettings() => _pushOnce(
  segnoCompanionSettingsRouteName,
  () =>
      (_) => const CompanionSettingsPage(),
);

/// Pushes the Displays settings page.
Future<void> openDisplaySettings() => _pushOnce(
  segnoDisplaySettingsRouteName,
  () =>
      (_) => const DisplaysSettingsPage(),
);

/// Pushes Setup › My sounds, the saved effect chains.
Future<void> openSoundsSettings() => _pushOnce(
  segnoSoundsSettingsRouteName,
  () =>
      (_) => const SetupSoundsPage(),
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

/// Pushes Setup › Pedal lights.
Future<void> openPedalLights() => _pushOnce(
  segnoPedalLightsRouteName,
  () =>
      (_) => const PedalLightsPage(),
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

/// Pushes Install from USB.
Future<void> openUsbUpdate() => _pushOnce(
  segnoUsbUpdateRouteName,
  () =>
      (_) => const UsbUpdatePage(),
);

/// Pushes the Controller firmware page.
Future<void> openControllerFirmware() => _pushOnce(
  segnoControllerFirmwareRouteName,
  () =>
      (_) => const ControllerFirmwarePage(),
);

/// Resets the open-route guard.
///
/// The guard is module-level and only released when a route pops, so a
/// widget test that leaves a route open wedges it for every later test in the
/// file: the open call then returns early and the page never appears.
@visibleForTesting
void resetSegnoNavigatorForTest() {
  _openRoutes.clear();
  _catalogueNotice = null;
  setupSheetEnabled = false;
}

/// Whether the Updates page is on screen (skip the update message).
bool get isSegnoUpdatesSettingsOpen =>
    _openRoutes.contains(segnoUpdateSettingsRouteName);

/// Whether Install from USB is on screen (skip its failure's message).
bool get isSegnoUsbUpdateOpen => _openRoutes.contains(segnoUsbUpdateRouteName);

/// Pushes the Setup home, the ten categories, onto the root navigator,
/// guarding against stacking duplicates from rapid triggers (the header
/// icon, a key and a menu item in one frame).
Future<void> openSegnoSettings() => _pushOnce(
  segnoSettingsRouteName,
  () =>
      (_) => const SetupHomePage(),
);
