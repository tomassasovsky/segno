/// The backing player's repository (#1200): the managed `Backing tracks`
/// store and the player that drives the engine's backing voice.
library;

export 'package:audio_values/audio_values.dart' show BackingEnd, EngineResult;

export 'src/audio_decoders.dart' show createMockAudioDecoder;
export 'src/backing_asset_store.dart'
    show BackingAssetStore, BackingCopier, BackingDigester, BackingDirSync;
export 'src/backing_repository.dart' show BackingRepository;
export 'src/internal_copier.dart' show internalBackingCopier;
export 'src/models/backing_asset.dart' show BackingAsset;
export 'src/models/backing_failure.dart'
    show BackingFailure, BackingFailureReason;
export 'src/models/backing_player_state.dart'
    show BackingNotice, BackingPlayerState;
export 'src/models/backing_transport.dart'
    show BackingEndEvent, BackingTransport;
