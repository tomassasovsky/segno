/// Data client for the console's rear power button.
///
/// `openPowerKeySource` opens an `EvdevPowerKeySource` on the console and
/// nothing elsewhere. The source reports each short press of `KEY_POWER`.
library;

export 'src/power_key_source.dart'
    show
        EvdevPowerKeySource,
        PowerKeyError,
        PowerKeySource,
        PowerKeyWarn,
        openPowerKeySource;
