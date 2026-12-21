import 'package:segno/app/segno_navigator.dart';
import 'package:segno/l10n/l10n.dart';

/// The ten places Setup leads, in the order the SetupHome board draws its
/// tiles: five on the top row, five under them.
enum SetupDestination {
  /// How the stage looks.
  appearance('appearance'),

  /// The loop: its mode, tempo, click and how takes start and play.
  loop('loop'),

  /// The pedal board.
  pedals('pedals'),

  /// The audio interface, its inputs and its outputs.
  io('io'),

  /// The saved effect chains.
  sounds('sounds'),

  /// MIDI controllers.
  midi('midi'),

  /// The two screens and the console lights.
  displays('displays'),

  /// Wi-Fi.
  network('network'),

  /// Internal storage and a USB drive.
  storage('storage'),

  /// Software updates.
  updates('updates');

  new(this.key);

  /// The tile's key suffix.
  final String key;

  /// The tile's name, and the page's title.
  String label(AppLocalizations l10n) => switch (this) {
    SetupDestination.appearance => l10n.setupAppearanceTitle,
    SetupDestination.loop => l10n.setupLoopTitle,
    SetupDestination.pedals => l10n.pedalSetupTitle,
    SetupDestination.io => l10n.setupIoTitle,
    SetupDestination.sounds => l10n.setupSoundsTitle,
    SetupDestination.midi => l10n.settingsMidiTitle,
    SetupDestination.displays => l10n.settingsDisplaysTitle,
    SetupDestination.network => l10n.settingsNetworkTitle,
    SetupDestination.storage => l10n.settingsStorageTitle,
    SetupDestination.updates => l10n.settingsUpdatesTitle,
  };

  /// Opens this destination's page over the Setup home, or null where the
  /// page is not built yet: Appearance comes with SEG-229.
  Future<void> Function()? get open => switch (this) {
    SetupDestination.appearance => null,
    SetupDestination.loop => openLoopSettings,
    SetupDestination.pedals => openPedalSetup,
    SetupDestination.io => openDeviceSettings,
    SetupDestination.sounds => openSoundsSettings,
    SetupDestination.midi => openMidiControls,
    SetupDestination.displays => openDisplaySettings,
    SetupDestination.network => openNetworkSettings,
    SetupDestination.storage => openStorageSettings,
    SetupDestination.updates => openUpdateSettings,
  };
}
