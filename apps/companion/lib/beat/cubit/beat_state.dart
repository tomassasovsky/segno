part of 'beat_cubit.dart';

/// The console's drum kits, its click and its time signature.
class const BeatState({
  /// Null on a console without instruments.
  final InstrumentsInfo? instruments,

  /// The kit that the pads play. Null when there is none.
  final KitInfo? kit,

  /// The input that [kit] plays into, which has its level.
  final InputInfo? input,

  /// The beats in a bar, and the note that a beat is.
  final (int, int)? signature,

  /// Whether the loops hold the [signature].
  final bool signatureLocked = false,
  final ClickInfo? click,
}) extends Equatable {
  List<KitInfo> get kits => instruments?.kits ?? const [];

  List<KitSound> get sounds => instruments?.sounds ?? const [];

  /// Whether the console takes another kit.
  bool get canAddKit => (instruments?.canAdd ?? false) && sounds.isNotEmpty;

  /// The sound of [kit], or null for a kit with sounds of the player's own.
  /// The console could not bring those back, so such a kit gets no other.
  KitSound? get sound =>
      sounds.where((sound) => sound.id == kit?.sound).firstOrNull;

  /// Why nobody hears the pads, or null when they sound.
  KitSilence? get silence => switch (input) {
    InputInfo(muted: true) => KitSilence.muted,
    InputInfo(heard: InputHeard.off) => KitSilence.unheard,
    InputInfo(heard: InputHeard.auto) => KitSilence.recordingOnly,
    _ => null,
  };

  @override
  List<Object?> get props => [
    instruments,
    kit,
    input,
    signature,
    signatureLocked,
    click,
  ];
}

/// Why a kit is not heard.
enum KitSilence {
  /// It is muted.
  muted,

  /// The console never plays it live.
  unheard,

  /// The console plays it live only while a track records it.
  recordingOnly,
}
