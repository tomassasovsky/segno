import 'dart:ui' show PlatformDispatcher;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter/widgets.dart' show basicLocaleListResolution;
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/companion/application/bridge_area.dart';
import 'package:segno/companion/application/command_answers.dart';
import 'package:segno/companion/application/edit_undo.dart';
import 'package:segno/companion/application/rig_shows.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/owned_setting.dart';
import 'package:segno/looper/model/tempo_lock.dart';
import 'package:segno/looper/model/tempo_state.dart';

/// The click, the time signature and the drum kits, for the companion app.
class BeatArea extends BridgeArea {
  /// Creates a [BeatArea].
  new({
    required this.looper,
    required this.fxPersistence,
    required this.tempo,
    required this.timing,
    required this.instruments,
    required this.undo,
    required this.takeLocked,
    required this.log,
  });

  /// The rig whose locks it asks.
  final LooperRepository looper;

  /// Whether a session is loading.
  final FxChainPersistence fxPersistence;

  /// The click and the time signature.
  final TempoSettings tempo;

  /// When a recording starts.
  final RecordTimingSettings timing;

  /// The instruments, or null on a console with none.
  final InstrumentSettings? instruments;

  /// The changes that a device can take back.
  final EditUndo undo;

  /// Whether the console takes no new instrument now.
  final bool Function() takeLocked;

  /// Where what went wrong goes.
  final LogSink log;

  /// The most gain the click takes.
  static const _loudestClick = 2.0;

  /// What the console's own kits play. Every other note of theirs is silent.
  static const _ownPads = [
    PadInfo(note: 36, kind: PadKind.kick),
    PadInfo(note: 38, kind: PadKind.snare),
    PadInfo(note: 39, kind: PadKind.clap),
    PadInfo(note: 42, kind: PadKind.hat),
  ];

  /// The Live device that is a kit, and the notes that its eight slots play.
  static const _slotKit = 'InstrumentImpulse';
  static const _slotNotes = [60, 62, 64, 65, 67, 69, 71, 72];

  /// The sounds that are kits. A build always has the same ones.
  late final List<String> _kitSounds = [
    for (final sound in instruments?.repository.sounds ?? <InstrumentSound>[])
      if (sound.isDrums) sound.id,
  ];

  @override
  Iterable<Stream<Object?>> get wakes => [
    tempo.stream,
    timing.stream,
    // A note changes the state too, and nothing that is shown.
    ?instruments?.repository.states
        .map((state) => state.workingCopy)
        .distinct(),
  ];

  @override
  void addTo(Map<String, StateValue> view, ViewAsk ask) {
    view[StateKeys.click] = ClickInfo(
      mode: tempo.clickModeOwner.live,
      gain: tempo.clickVolumeOwner.live,
      timing: timing.owner.live.defaultTiming,
    );
    final repository = instruments?.repository;
    if (repository == null) return;
    view[StateKeys.instruments] = InstrumentsInfo(
      kits: [
        for (final instrument in repository.workingCopy.instruments)
          if (_padsOf(instrument) case final pads?)
            KitInfo(
              id: instrument.id,
              input: instrument.source,
              name: instrument.name,
              // A device is none of the sounds below, so no other is offered.
              sound: switch (instrument.sound) {
                PatchSound(:final id) => id,
                AbletonSound(:final device) => device,
              },
              pads: pads,
            ),
      ],
      sounds: [
        for (final id in _kitSounds)
          KitSound(id: id, name: _soundName(ask.l10n, id)),
      ],
      // Adding clears what a removed instrument left behind first.
      canAdd:
          repository.workingCopy.freeSlot != null ||
          repository.workingCopy.tombstones.isNotEmpty,
    );
  }

  /// The pads of [instrument], or null when it is no kit or cannot play.
  List<PadInfo>? _padsOf(Instrument? instrument) => switch (instrument?.sound) {
    PatchSound(:final id) when _kitSounds.contains(id) => _ownPads,
    AbletonSound(device: _slotKit, :final zones)
        when !instruments!.repository.state.unavailable.contains(
          instrument!.id,
        ) =>
      [
        for (final (slot, note) in _slotNotes.indexed)
          // An empty slot plays nothing.
          if (zones.any((zone) => zone.values['Slot'] == slot))
            PadInfo(
              note: note,
              kind: PadKind.values[PadKind.pad1.index + slot],
            ),
      ],
    _ => null,
  };

  /// The text of the sound [id], whose key has a capital for each hyphen.
  static String _soundName(AppLocalizations l10n, String id) =>
      l10n.instrumentsSound(
        id.replaceAllMapped(
          RegExp('-([a-z])'),
          (match) => match[1]!.toUpperCase(),
        ),
      );

  /// Sets the time signature.
  Future<CommandAnswer> setSignature(SetSignature command) async {
    final SetSignature(:numerator, :denominator) = command;
    final refused = !kValidTimeSignatures.contains((numerator, denominator))
        ? CommandReason.invalid
        : fxPersistence.sessionTransitionActive
        ? CommandReason.sessionBusy
        // Read live: the engine takes one over a loop, and drops it later.
        : signatureLocked(looper.state)
        ? CommandReason.locked
        : null;
    if (refused != null) return CommandAnswer.refused(refused);
    CommandReason? unsaved;
    try {
      await tempo.setTimeSignature(numerator, denominator);
    } on Object catch (error, stack) {
      // It saves last, so the signature holds all the same.
      log.error('companion signature save', error: error, stack: stack);
      unsaved = CommandReason.notSaved;
    }
    final shown = await rigShows(
      looper,
      (state) =>
          state.transport.tsNum == numerator &&
          state.transport.tsDen == denominator,
    );
    return shown
        ? CommandAnswer.ok(reason: unsaved)
        : const CommandAnswer.refused(CommandReason.notReady);
  }

  /// Sets when the click is heard.
  Future<CommandAnswer> setClickMode(SetClickMode command) =>
      _set(tempo.clickModeOwner, () => tempo.clickModeOwner.set(command.mode));

  /// Sets how loud the click is.
  Future<CommandAnswer> setClickLevel(SetClickLevel command) async {
    final gain = command.gain;
    // The other way round, a value that is no number would pass.
    if (!(gain >= 0 && gain <= _loudestClick)) {
      return const CommandAnswer.refused(CommandReason.invalid);
    }
    return await _set(
      tempo.clickVolumeOwner,
      () => tempo.clickVolumeOwner.set(gain),
    );
  }

  /// Sets when a recording starts.
  Future<CommandAnswer> setRecordTiming(SetRecordTiming command) =>
      _set(timing.owner, () async {
        final outcome = await timing.setTiming(command.timing);
        return SettingOutcome(
          SettingStatus.values.byName(outcome.status.name),
          engineResult: outcome.engineResult,
          error: outcome.error,
        );
      });

  /// Plays one note of a kit and lets it go at once: a kit's hit rings to its
  /// end by itself, and a finger that leaves a phone may never be heard of.
  Future<CommandAnswer> hitPad(HitPad command) async {
    final HitPad(:kit, :note, :velocity) = command;
    if (velocity < 1 || velocity > 127) {
      return const CommandAnswer.refused(CommandReason.invalid);
    }
    if (fxPersistence.sessionTransitionActive) {
      return const CommandAnswer.refused(CommandReason.sessionBusy);
    }
    final pads = _padsOf(_instrument(kit)) ?? const [];
    if (!pads.any((pad) => pad.note == note)) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    final notes = instruments!.repository.notes;
    if (notes.press(kit, [note], velocity: velocity) case final token?) {
      notes.release(token);
    }
    return const CommandAnswer.ok();
  }

  /// Adds a kit, named in the console's language as the console would.
  Future<CommandAnswer> addKit(AddKit command) async {
    final settings = instruments;
    if (settings == null || !_kitSounds.contains(command.sound)) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    final refused =
        _refusal(settings.owner) ??
        (takeLocked() ? CommandReason.notReady : null);
    if (refused != null) return CommandAnswer.refused(refused);
    final (:refusal, :outcome, :hearLive) = await settings.add(
      soundId: command.sound,
      name: _newName(command.sound),
    );
    if (refusal != null) {
      return const CommandAnswer.refused(CommandReason.noRoom);
    }
    if (outcome != null && !outcome.isOk) return answerOfSetting(outcome);
    return CommandAnswer.ok(
      // It is there, but nobody hears it.
      reason: hearLive == null || hearLive.isOk
          ? null
          : hearLive.error == null
          ? CommandReason.notReady
          : CommandReason.notSaved,
    );
  }

  String _newName(String sound) {
    final l10n = lookupAppLocalizations(
      basicLocaleListResolution(
        PlatformDispatcher.instance.locales,
        AppLocalizations.supportedLocales,
      ),
    );
    final base = _soundName(l10n, sound);
    final taken = {
      for (final instrument in instruments!.repository.workingCopy.instruments)
        instrument.name,
    };
    var name = base;
    for (var n = 2; taken.contains(name); n++) {
      name = '$base $n';
    }
    return name;
  }

  /// Gives a kit another sound.
  Future<CommandAnswer> setKitSound(
    SetKitSound command, {
    required String deviceId,
  }) async {
    final SetKitSound(:kit, :sound) = command;
    // The player's own kit has no sound of these, and would be lost.
    if (!_isKitSound(_instrument(kit)?.sound) || !_kitSounds.contains(sound)) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    final settings = instruments!;
    final revision = looper.sessionRevision;
    // What it plays when this write has its turn, which others may change
    // until then.
    Sound? old;
    final answer = await _set(
      settings.owner,
      () => settings.chooseSound(
        kit,
        sound,
        replaces: (current) {
          old = current;
          // Choosing it again would put its parameters back.
          return current is PatchSound &&
              _isKitSound(current) &&
              current.id != sound;
        },
      ),
    );
    if (answer.status != ResultStatus.ok) return answer;
    final replaced = old;
    if (replaced is! PatchSound || !_isKitSound(replaced)) {
      return const CommandAnswer.refused(CommandReason.notFound);
    }
    final left = PatchSound(
      id: sound,
      params: settings.repository.soundDefaults(sound)!,
    );
    if (replaced.id == sound || _instrument(kit)?.sound != left) return answer;
    return CommandAnswer.ok(
      reason: answer.reason,
      // Its id alone would bring it back without what the player had tuned.
      undo: undo.keep(
        deviceId,
        EditStep(
          revision: revision,
          stands: () => _instrument(kit)?.sound == left,
          back: () =>
              _set(settings.owner, () => settings.restoreSound(kit, replaced)),
        ),
      ),
    );
  }

  bool _isKitSound(Sound? sound) =>
      sound is PatchSound && _kitSounds.contains(sound.id);

  Instrument? _instrument(String id) =>
      instruments?.repository.workingCopy.byId(id);

  Future<CommandAnswer> _set(
    SettingsOwner<Object, Object?> owner,
    Future<SettingOutcome> Function() write,
  ) async {
    final refused = _refusal(owner);
    return refused == null
        ? answerOfSetting(await write())
        : CommandAnswer.refused(refused);
  }

  /// Why [owner] would take no value now. It says so on the console too,
  /// where nobody has done anything.
  CommandReason? _refusal(SettingsOwner<Object, Object?> owner) =>
      fxPersistence.sessionTransitionActive
      ? CommandReason.sessionBusy
      : owner.captureLocked
      ? CommandReason.locked
      : owner.ready
      ? null
      : owner.initialized
      ? CommandReason.notSaved
      : CommandReason.notReady;
}
