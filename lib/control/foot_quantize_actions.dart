import 'dart:async';

import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/model/audio_tempo.dart';

/// Quantize's pedals over the setting the Loop pages also change (SEG-306).
/// Control owns contacts and selection; this component keeps no setting.
class FootQuantizeActions {
  /// Connects the shared repository and settings; without [settings] a change
  /// does nothing.
  const new({required this.repository, required this.settings});

  /// The published settings and the as-played switch.
  final LooperRepository repository;

  /// The stored settings; it reports its own failures.
  final SettingsOwner<InheritSnapshot<LoopQuantize>, int?>? settings;

  /// Reads the same projection used by the screen, without retaining it.
  FootQuantizeProjection project(
    FootQuantizeSelection selection, {
    required int bank,
    LooperState? looper,
  }) => projectFootQuantize(looper ?? repository.state, selection, bank: bank);

  /// Moves each of [channels] [delta] note values finer; one at the end stays
  /// while the others step.
  void step(Set<int> channels, int delta) =>
      _change(channels, (setting) => stepLoopQuantize(setting, delta));

  /// Sets each of [channels] to Off, its amount kept.
  void off(Set<int> channels) => _change(
    channels,
    (setting) => LoopQuantize(LoopQuantizeNote.off, amount: setting.amount),
  );

  /// Changes the amount of each of [channels] by [percent], within 0 to 100.
  /// A track set to Off keeps its own, as on its Loop page.
  void turnAmount(Set<int> channels, int percent) => _change(
    channels,
    (setting) => setting.note == LoopQuantizeNote.off
        ? setting
        : LoopQuantize(
            setting.note,
            amount: (setting.amount + percent).clamp(0, 100),
          ),
  );

  /// Turns every track's Quantize off, the settings kept, or back on. Whether
  /// the engine took it.
  Future<bool> toggleAsPlayed() async =>
      (await repository.setLoopQuantizeBypass(
        bypassed: !repository.state.loopQuantizeBypass,
      )).isOk;

  /// One relative write per track, so quick presses add up and a slow one
  /// takes the turns made meanwhile with it.
  void _change(
    Set<int> channels,
    LoopQuantize Function(LoopQuantize setting) change,
  ) {
    for (final channel in channels) {
      final address = AudioTempoAddress.track(channel);
      unawaited(
        settings?.update(
          (live) {
            final before = live.effective(channel);
            final after = change(before);
            return after == before ? null : live.withValue(address, after);
          },
          address: address,
          relative: true,
        ),
      );
    }
  }
}
