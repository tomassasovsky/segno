/// Persists Segno settings (per-device latency calibration, audio config, UI).
library;

export 'package:audio_values/audio_values.dart' show FadeUnit;
export 'package:local_storage_client/local_storage_client.dart'
    show KeyValueStore, KeyValueStoreException;

export 'src/appearance_settings.dart';
export 'src/console_led_settings.dart';
export 'src/display_role.dart';
export 'src/fade_durations.dart';
export 'src/midi_sync_settings.dart';
export 'src/pedal_hold_time.dart';
export 'src/readout_view_setup.dart';
export 'src/settings_repository.dart'
    show
        MidiSettingsSaveException,
        PedalSetupSaveException,
        RecordTimingCheckpoint,
        SettingsRepository,
        StoredAudioConfig,
        StoredInputSetup,
        StoredMixSettings,
        StoredOutputSetup;
export 'src/visible_area.dart'
    show VisibleArea, clampVisibleArea, kMaxVisibleAreaInset, kWholePanel;
