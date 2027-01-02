@Tags(['fuzz'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/companion/application/fx_area.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/l10n/gen/app_localizations_es.dart';
import 'package:segno/looper/model/board_control.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno/looper/model/sound_board.dart' show PedalKind;

import '../../helpers/test_asset_bundle.dart';
import '../../helpers/test_fx_catalogue.dart';
import '../helpers/companion_rig.dart';
import '../helpers/full_disk.dart';

const _ok = CommandAnswer.ok();
const _voice = 'input:0';
const _voiceChain = FxAddress(stage: FxStage.input);
final Matcher _isDone = isA<CommandAnswer>()
    .having((answer) => answer.status, 'status', ResultStatus.ok)
    .having((answer) => answer.reason, 'reason', isNull)
    .having((answer) => answer.undo, 'undo', isNotNull);

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

/// The pedals of a chain, and whether the chain is on.
typedef _ChainOf = (List<TrackEffect>, bool) Function(LooperRepository looper);

extension on CompanionRig {
  BoardInfo board(String spot, {String language = 'en'}) =>
      shown(StateKeys.board(spot), boards: {spot}, language: language);

  Map<String, PedalSettings> knobs(String spot) =>
      shown<KnobsInfo>(StateKeys.knobs(spot), boards: {spot}).pedals;

  List<PedalInfo> pedals(String spot) => [
    for (final run in board(spot).runs) ...run.pedals,
  ];

  /// The drawings of the pedals of [spot], in order, and which are on.
  List<(String, bool)> lit(String spot) {
    final settings = knobs(spot);
    return [
      for (final pedal in pedals(spot)) (pedal.look, settings[pedal.slot]!.on),
    ];
  }

  /// Puts a new [look] at the end of [chain] and answers how it is shown.
  Future<PedalInfo> add(String look, {String chain = _voice}) async {
    final spot = chain.startsWith('loop:')
        ? 'track:${chain.split(':')[1]}'
        : chain;
    List<PedalInfo> there() => [
      for (final pedal in pedals(spot))
        if (pedal.chain == chain) pedal,
    ];
    final before = there().length;
    final answer = await run(AddPedal(chain: chain, index: before, look: look));
    expect(answer, _isDone, reason: look);
    return there().last;
  }

  Future<void> undo(CommandAnswer answer) async =>
      expect(await run(UndoEdit(answer.undo!)), _ok);

  /// The shelf, once the ready-made sounds are read.
  Future<ShelfInfo> shelf({String language = 'en'}) async {
    Map<String, StateValue> view() =>
        bridge.view(boards: const {}, language: language, shelf: true);
    await until(() => view().containsKey(StateKeys.shelf), what: 'shelf');
    return view()[StateKeys.shelf]! as ShelfInfo;
  }

  /// Has [sounds] saved, and no others.
  Future<void> saveSounds(List<FxUserPreset> sounds) async {
    final presets = runtime.fxPresets;
    for (final FxUserPreset(:id) in [...presets.state]) {
      await presets.remove(id);
    }
    for (final (at, sound) in sounds.indexed) {
      await presets.restore(sound, at: at);
    }
  }
}

/// Holds the next save of a track's pedals, or of the player's sounds, until
/// [gate].
class _SlowStore extends FakeKeyValueStore {
  Completer<void>? gate;
  bool waits = false;

  @override
  Future<void> setString(String key, String value) async {
    if (gate != null &&
        (key.startsWith('track_fx_chain') || key == 'fx_user_presets')) {
      waits = true;
      await gate!.future;
    }
    await super.setString(key, value);
  }

  @override
  Future<void> remove(String key) async {
    if (gate != null && key.startsWith('track_fx_chain')) {
      waits = true;
      await gate!.future;
    }
    await super.remove(key);
  }
}

FxUserPreset _mine(String id, String name) => FxUserPreset(
  id: id,
  name: name,
  isRack: true,
  entries: [
    BuiltInEffect(type: TrackEffectType.overdrive, module: 'Overdrive'),
    BuiltInEffect(type: TrackEffectType.echo, enabled: false),
  ],
);

void main() {
  late FxCatalogue readyMade;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    readyMade = await FxCatalogueRepository(
      source: AssetBundleFxCatalogueSource(TestAssetBundle()),
    ).catalogue();
  });

  Future<CompanionRig> boot() =>
      CompanionRig.boot(catalogue: TestFxCatalogue(loaded: readyMade));

  group('$FxArea, over the native engine', () {
    group('swaps a pedal', () {
      test('for another in its place, one step to take back', () async {
        final rig = await boot();
        await rig.add('Overdrive');
        final wah = await rig.add('Wah');
        await rig.add('Reverb');

        final answer = await rig.run(
          SwapPedal(chain: _voice, slot: wah.slot, look: 'Delay'),
        );
        expect(answer, _isDone);
        List<String> looks() => [
          for (final pedal in rig.pedals(_voice)) pedal.look,
        ];
        expect(looks(), ['Overdrive', 'Delay', 'Reverb']);

        await rig.undo(answer);
        expect(looks(), ['Overdrive', 'Wah', 'Reverb']);
        expect(rig.pedals(_voice)[1].slot, wah.slot);
      });

      test('that is not on the shelf or the board: not at all', () async {
        final rig = await boot();
        final wah = await rig.add('Wah');
        for (final (slot, look) in [(wah.slot, 'Piano'), ('gone', 'Delay')]) {
          expect(
            await rig.run(SwapPedal(chain: _voice, slot: slot, look: look)),
            _refused(CommandReason.notFound),
          );
        }
        expect(rig.pedals(_voice).single.slot, wah.slot);
      });
    });

    group('copies a pedal', () {
      test('as it is set, to the end of every kind of board', () async {
        final rig = await boot();
        final delay = await rig.add('Delay');
        final knob = delay.controls[1].index;
        await rig.run(
          SetKnob(chain: _voice, slot: delay.slot, index: knob, setting: 0.8),
        );
        await rig.run(SetPedalOn(chain: _voice, slot: delay.slot, on: false));

        for (final to in ['input:1', 'track:0', 'allTracks', 'output:0']) {
          await rig.add('Wah', chain: to);

          final answer = await rig.run(
            CopyPedal(chain: _voice, slot: delay.slot, to: to),
          );
          expect(answer, _isDone, reason: to);
          expect(
            [for (final pedal in rig.pedals(to)) pedal.look],
            ['Wah', 'Delay'],
            reason: to,
          );
          final copy = rig.pedals(to).last.slot;
          expect(copy, isNot(delay.slot));
          expect(rig.knobs(to)[copy]!.on, isFalse);
          expect(
            rig.knobs(to)[copy]!.values,
            rig.knobs(_voice)[delay.slot]!.values,
          );

          await rig.undo(answer);
          expect(rig.pedals(to).single.look, 'Wah', reason: to);
        }
        expect(rig.pedals(_voice).single.slot, delay.slot);
      });

      test('to a track whose echoes end with Stop, where its own do '
          'too', () async {
        final rig = await boot();
        final delay = await rig.add('Delay');
        await rig.record(0);
        await rig.run(const SetTrails(spot: 'track:0', on: false));

        final answer = await rig.run(
          CopyPedal(chain: _voice, slot: delay.slot, to: 'track:0'),
        );

        expect(answer, _isDone);
        expect(
          rig.shown<TrailsInfo>(StateKeys.trails).spots['track:0'],
          Trails.off,
        );
      });

      test('not to a board that is not there, nor to a full one', () async {
        final rig = await boot();
        final wah = await rig.add('Wah');
        // Off, so that only their number counts.
        await rig.run(SetPedalOn(chain: _voice, slot: wah.slot, on: false));
        Future<CommandAnswer> copy(String to) =>
            rig.run(CopyPedal(chain: _voice, slot: wah.slot, to: to));

        expect(await copy('input:99'), _refused(CommandReason.notFound));
        for (var i = 0; i < kTrackEffectMax; i++) {
          expect(await copy('output:0'), _isDone);
        }
        expect(await copy('output:0'), _refused(CommandReason.noRoom));
      });
    });

    group('puts a pedal back to how it comes', () {
      test('every control at once, one step to take back', () async {
        final rig = await boot();
        final pedal = await rig.add('Reverb');
        final fresh = rig.knobs(_voice);
        for (final control in pedal.controls.take(3)) {
          await rig.run(
            SetKnob(
              chain: _voice,
              slot: pedal.slot,
              index: control.index,
              setting: control.rest > 0.5 ? 0 : 1,
            ),
          );
        }
        final turned = rig.knobs(_voice);
        expect(turned, isNot(fresh));

        final answer = await rig.run(
          ResetPedal(chain: _voice, slot: pedal.slot),
        );
        expect(answer, _isDone);
        expect(rig.knobs(_voice), fresh);

        await rig.undo(answer);
        expect(rig.knobs(_voice), turned);
      });

      test('also where one control sets another', () async {
        // Mid Freq of the Dub Rack's EQ (15) sets its Mid Gain (7).
        final rig = await boot();
        const eq = TrackEffectType.eq;
        List<double> params() =>
            (rig.looper.monitorEffects(0).single as BuiltInEffect).params;
        rig.looper.setMonitorEffects(
          input: 0,
          effects: [
            BuiltInEffect(
              type: eq,
              slotId: 'eq',
              module: 'Parametric EQ',
              variant: 'Dub Rack',
            ),
          ],
        );
        final fresh = params();
        for (final turns in [
          [(15, 0.1), (7, 0.9)],
          // The gain is where it comes, and the other one is not.
          [(15, 0.1), (7, fresh[7])],
        ]) {
          for (final (index, setting) in turns) {
            await rig.run(
              SetKnob(
                chain: _voice,
                slot: 'eq',
                index: index,
                setting: setting,
              ),
            );
          }
          final turned = params();

          final answer = await rig.run(
            const ResetPedal(chain: _voice, slot: 'eq'),
          );
          expect(params(), fresh);

          await rig.undo(answer);
          expect(params(), turned);
        }
      });

      test('with nothing to take back when it is as it comes', () async {
        final rig = await boot();
        final pedal = await rig.add('Reverb');
        expect(await rig.run(ResetPedal(chain: _voice, slot: pedal.slot)), _ok);
      });

      test('and not back over a knob turned since', () async {
        final rig = await boot();
        final pedal = await rig.add('Reverb');
        SetKnob turn(double setting) => SetKnob(
          chain: _voice,
          slot: pedal.slot,
          index: pedal.controls.first.index,
          setting: setting,
        );
        await rig.run(turn(0.9));
        final answer = await rig.run(
          ResetPedal(chain: _voice, slot: pedal.slot),
        );
        await rig.run(turn(0.1));

        expect(
          await rig.run(UndoEdit(answer.undo!)),
          _refused(CommandReason.notFound),
        );
      });
    });

    group('has a pedal follow the beat', () {
      test('or run free for as long as its note was, and back', () async {
        final rig = await boot();
        // The Delay comes with the time of its note at 120.
        await rig.run(const SetTempo(90));
        final pedal = await rig.add('Delay');
        PedalSettings now() => rig.knobs(_voice)[pedal.slot]!;
        PedalControl time() => rig.pedals(_voice).single.controls.first;
        final note = now();
        final noteAt = time();
        expect(note.onBeat, isTrue);
        expect(noteAt.choices, isNotNull);

        final free = await rig.run(
          SetPedalOnBeat(chain: _voice, slot: pedal.slot, onBeat: false),
        );
        expect(free, _isDone);
        expect(now().onBeat, isFalse);
        expect(time().choices, isNull);
        final entry = rig.looper.monitorEffects(0).single as BuiltInEffect;
        final way = fxNoteTimes(entry.type).single;
        expect(
          entry.params[way.time],
          closeTo(
            way.settingOfNote(entry, bpm: 90, tsNum: 4, tsDen: 4),
            0.0005,
          ),
        );

        final beat = await rig.run(
          SetPedalOnBeat(chain: _voice, slot: pedal.slot, onBeat: true),
        );
        expect(beat, _isDone);
        expect((now(), time()), (note, noteAt));

        await rig.undo(beat);
        expect(now().onBeat, isFalse);
        await rig.undo(free);
        expect((now(), time()), (note, noteAt));
      });

      test('by the tempo of the loop that plays', () async {
        final rig = await boot();
        final pedal = await rig.add('Delay');
        await rig.record(0);
        await rig.until(
          () => rig.looper.lastState.loopBpm != null,
          what: 'the tempo of the loop',
        );
        final bpm = rig.looper.lastState.loopBpm!;
        expect(bpm, isNot(closeTo(rig.transport.bpm, 1)));

        await rig.run(
          SetPedalOnBeat(chain: _voice, slot: pedal.slot, onBeat: false),
        );

        final entry = rig.looper.monitorEffects(0).single as BuiltInEffect;
        final way = fxNoteTimes(entry.type).single;
        expect(
          entry.params[way.time],
          closeTo(
            way.settingOfNote(entry, bpm: bpm, tsNum: 4, tsDen: 4),
            0.0005,
          ),
        );
      });

      test('with both its times when it has two', () async {
        final rig = await boot();
        final pedal = await rig.add('Harmonizer');
        final answer = await rig.run(
          SetPedalOnBeat(chain: _voice, slot: pedal.slot, onBeat: false),
        );
        expect(answer, _isDone);
        final entry = rig.looper.monitorEffects(0).single as BuiltInEffect;
        expect(fxNoteTimes(entry.type).map((time) => time.onTime(entry)), [
          true,
          true,
        ]);
        await rig.undo(answer);
        expect(rig.knobs(_voice)[pedal.slot]!.onBeat, isTrue);
      });

      test('with nothing to do when it does already', () async {
        final rig = await boot();
        final pedal = await rig.add('Delay');
        expect(
          await rig.run(
            SetPedalOnBeat(chain: _voice, slot: pedal.slot, onBeat: true),
          ),
          _ok,
        );
      });

      test('only when it has a time', () async {
        final rig = await boot();
        final pedal = await rig.add('Overdrive');
        expect(rig.knobs(_voice)[pedal.slot]!.onBeat, isNull);
        expect(
          await rig.run(
            SetPedalOnBeat(chain: _voice, slot: pedal.slot, onBeat: true),
          ),
          _refused(CommandReason.invalid),
        );
      });
    });

    test('shows a pedal, its names in the language of the link', () async {
      final rig = await boot();
      expect(rig.board(_voice).runs.single.pedals, isEmpty);
      expect(rig.board(_voice).sound, const BoardSound(changed: false));

      final pedal = await rig.add('Reverb');
      final board = rig.board(_voice);
      expect(board.runs.single.input, 0);
      expect(board.runs.single.chains, [_voice]);
      expect(pedal.chain, _voice);
      expect(pedal.plugin, isFalse);
      expect(rig.lit(_voice), [('Reverb', true)]);
      expect(rig.input(0).looks, const [LookInfo(look: 'Reverb', on: true)]);
      expect(rig.input(1).looks, isEmpty);

      final es = AppLocalizationsEs();
      final spanish = rig.board(_voice, language: 'es').runs.single.pedals;
      expect(
        [for (final control in spanish.single.controls) control.label],
        [
          for (final control in boardControls(
            es,
            rig.looper.monitorEffects(0).single,
          ))
            control.label,
        ],
      );
      expect(
        spanish.single.controls.first.label,
        isNot(pedal.controls.first.label),
      );
    });

    test('shows a board only to a link that watches it', () async {
      final rig = await boot();
      await rig.add('Reverb');
      Iterable<String> keys(Set<String> boards) => rig.bridge
          .view(boards: boards, language: 'en', shelf: false)
          .keys
          .where((key) => key.contains('board/') || key.contains('knobs/'));
      expect(keys({}), isEmpty);
      expect(keys({_voice}), ['board/input:0', 'knobs/input:0']);
      // What the rig does not have, and what is no board.
      expect(keys({'track:9', 'input:7', 'loop:0:0'}), isEmpty);
    });

    test('says of every control what the console says', () async {
      final rig = await boot();
      final l10n = AppLocalizationsEn();
      for (final look in PedalKind.values.expand((kind) => kind.pedals)) {
        final pedal = await rig.add(look);
        expect(pedal.look, look);
        expect(pedal.controls, isNotEmpty, reason: look);
        expect(
          pedal.controls.any((control) => control.face),
          // The two that are all treadle.
          look != 'Wah' && look != 'Whammy',
          reason: '$look has knobs',
        );
        List<BoardControl> controls() =>
            boardControls(l10n, rig.looper.monitorEffects(0).single);
        for (final (i, PedalControl(:index, :label, :rest, :choices))
            in pedal.controls.indexed) {
          final control = controls()[i];
          final what = '$look, $label';
          expect(label, control.label);
          if (choices != null) {
            expect(choices, [
              for (var at = 0; at < control.param.steps; at++)
                control.text(l10n, at: at / (control.param.steps - 1)),
            ], reason: what);
          }
          expect(control.param.isStepped, choices != null, reason: what);
          for (var at = 0; at < 10; at++) {
            final setting = at / 9;
            final turned = SetKnob(
              chain: _voice,
              slot: pedal.slot,
              index: index,
              setting: setting,
            );
            expect(await rig.run(turned), _ok, reason: what);
            final shown = rig.knobs(_voice)[pedal.slot]!.values[index];
            // A choice can bring other controls: it is not here then.
            if (shown == null) break;
            expect(shown.text, controls()[i].text(l10n), reason: what);
            if (choices == null) {
              expect(shown.setting, closeTo(setting, .0001), reason: what);
              expect(shown.text, control.text(l10n, at: setting));
            } else {
              final position = (shown.setting * (choices.length - 1)).round();
              expect(shown.text, choices[position], reason: what);
              expect(position, (setting * (choices.length - 1)).round());
            }
          }
          await rig.run(
            SetKnob(
              chain: _voice,
              slot: pedal.slot,
              index: index,
              setting: rest,
            ),
          );
        }
        await rig.run(RemovePedal(chain: _voice, slot: pedal.slot));
      }
    });

    test('loads each ready-made sound by its id', () async {
      final rig = await boot();
      final shelf = await rig.shelf();
      final sounds = [for (final family in shelf.families) ...family.sounds];
      expect(sounds, hasLength(159));
      expect(sounds.map((sound) => sound.id).toSet(), hasLength(159));
      expect(sounds.where((sound) => sound.name == 'Double'), hasLength(2));
      for (final SoundInfo(:id, :name, :looks) in sounds) {
        expect(
          await rig.run(LoadSound(spot: _voice, sound: id)),
          _isDone,
          reason: name,
        );
        expect(
          rig.board(_voice).sound,
          BoardSound(id: id, name: name, changed: false),
        );
        expect(rig.input(0).looks, looks, reason: name);
      }

      // And none at all.
      final none = await rig.run(const LoadSound(spot: _voice, sound: null));
      expect(none, _isDone);
      expect(rig.input(0).looks, isEmpty);
      await rig.undo(none);
      expect(rig.board(_voice).sound.name, sounds.last.name);
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('has the pedals of the shelf, and the families without their last '
        'word', () async {
      final rig = await boot();
      final shelf = await rig.shelf();
      expect(
        [
          for (final group in shelf.groups)
            [for (final pedal in group.pedals) pedal.look],
        ],
        [for (final kind in PedalKind.values) kind.pedals],
      );
      expect(
        [for (final family in shelf.families) family.name],
        [
          'Drum',
          'Dub',
          "Ed's",
          'Guitar',
          'Lo-Fi',
          'Rhythmic',
          'Studio',
          'Vocal',
          'Vocal Tuner',
        ],
      );
      final es = AppLocalizationsEs();
      final spanish = await rig.shelf(language: 'es');
      expect(spanish.groups.first.name, es.boardDrive);
      expect(spanish.groups[1].name, es.boardReverb);
    });

    test('a pedal switched on in a dark rack lights only itself', () async {
      final rig = await boot();
      final shelf = await rig.shelf();
      final sound = shelf.families
          .expand((family) => family.sounds)
          .firstWhere((sound) => sound.looks.length > 3);
      await rig.run(LoadSound(spot: _voice, sound: sound.id));
      final rack = rig.looper.monitorEffects(0).first.rack!;
      rig.runtime.fxEdits.setGroupEnabled(_voiceChain, rack.id, enabled: false);
      expect(rig.lit(_voice).map((pedal) => pedal.$2), everyElement(isFalse));

      final pedal = rig.pedals(_voice)[1];
      final on = await rig.run(
        SetPedalOn(chain: _voice, slot: pedal.slot, on: true),
      );
      expect(on, _isDone);
      expect(rig.lit(_voice), [
        for (final (i, look) in sound.looks.indexed) (look.look, i == 1),
      ]);

      await rig.undo(on);
      expect(rig.lit(_voice).map((pedal) => pedal.$2), everyElement(isFalse));
      expect(rig.looper.monitorEffects(0).first.rack!.bypassed, isTrue);
      expect(
        rig.looper.monitorEffects(0).map((entry) => entry.enabled),
        everyElement(isTrue),
      );
    });

    test('puts the switch back when there is no room', () async {
      final rig = await boot();
      final big = BuiltInEffect(type: TrackEffectType.roomVerb);
      // Off, so that it costs nothing yet.
      rig.looper.setTrackEffects(
        channel: 0,
        effects: [big.copyWith(enabled: false, module: 'Reverb')],
      );
      var answer = _ok;
      for (var i = 0; i < 200 && answer.status == ResultStatus.ok; i++) {
        answer = await rig.run(
          AddPedal(chain: 'track:${1 + i % 7}', index: 0, look: 'Reverb'),
        );
      }
      expect(answer, _refused(CommandReason.noRoom));

      final slot = rig.pedals('track:0').single.slot;
      expect(
        await rig.run(SetPedalOn(chain: 'track:0', slot: slot, on: true)),
        _refused(CommandReason.noRoom),
      );
      expect(rig.lit('track:0'), [('Reverb', false)]);
    });

    test('keeps every pedal when a sound has no room', () async {
      final rig = await boot();
      await rig.record(0);
      await rig.add('Echo', chain: 'loop:0:0');
      await rig.add('Overdrive', chain: 'track:0');
      var answer = _ok;
      for (var i = 0; i < 200 && answer.status == ResultStatus.ok; i++) {
        answer = await rig.run(
          AddPedal(chain: 'track:${1 + i % 7}', index: 0, look: 'Reverb'),
        );
      }
      int cost(FxPreset preset) => [
        for (final entry in fxRackEntries(preset, onlyEnabled: true))
          fxEntryCostNs(entry),
      ].fold(0, (all, each) => all + each);
      final heaviest = readyMade.presets.reduce(
        (a, b) => cost(a) > cost(b) ? a : b,
      );
      expect(
        await rig.run(LoadSound(spot: 'track:0', sound: heaviest.id)),
        _refused(CommandReason.noRoom),
      );
      expect(rig.lit('track:0'), const [('Echo', true), ('Overdrive', true)]);
    });

    test('effects off and on again are one step each', () async {
      final rig = await boot();
      await rig.record(0);
      await rig.add('Reverb', chain: 'track:0');
      final echo = await rig.add('Echo', chain: 'loop:0:0');
      await rig.run(SetPedalOn(chain: 'loop:0:0', slot: echo.slot, on: false));
      const before = [('Echo', false), ('Reverb', true)];
      expect(rig.lit('track:0'), before);

      final off = await rig.run(const SetEffectsOn(spot: 'track:0', on: false));
      expect(off, _isDone);
      expect(rig.lit('track:0'), const [('Echo', false), ('Reverb', false)]);
      expect(rig.track(0).looks, const [
        LookInfo(look: 'Echo', on: false),
        LookInfo(look: 'Reverb', on: false),
      ]);
      final on = await rig.run(const SetEffectsOn(spot: 'track:0', on: true));
      expect(rig.lit('track:0'), before);
      await rig.undo(on);
      await rig.undo(off);
      expect(rig.lit('track:0'), before);
      final reverb = rig.pedals('track:0').last;
      await rig.run(SetPedalOn(chain: 'track:0', slot: reverb.slot, on: false));
      // Every one is off by its own switch, so on is for them all.
      final each = await rig.run(const SetEffectsOn(spot: 'track:0', on: true));
      expect(rig.lit('track:0'), const [('Echo', true), ('Reverb', true)]);
      await rig.undo(each);
      expect(rig.lit('track:0'), const [('Echo', false), ('Reverb', false)]);
      await rig.run(const SetEffectsOn(spot: 'track:0', on: true));
      // Nothing to do, so nothing to take back.
      expect(await rig.run(const SetEffectsOn(spot: 'track:0', on: true)), _ok);
    });

    test('a turned knob sends under 200 bytes', () async {
      final rig = await boot();
      final pedal = await rig.add('Reverb');
      Map<String, StateValue> view() =>
          rig.bridge.view(boards: {_voice}, language: 'en', shelf: false);
      final before = view();
      expect(
        await rig.run(
          SetKnob(
            chain: _voice,
            slot: pedal.slot,
            index: pedal.controls.first.index,
            setting: 1 / 3,
          ),
        ),
        _ok,
      );
      final after = view();
      final changed = {
        for (final MapEntry(:key, :value) in after.entries)
          if (before[key] != value) key: value,
      };
      expect(changed.keys, ['knobs/input:0']);
      final frame = CompanionCodec.encode(Patch(revision: 1, state: changed));
      expect(utf8.encode(frame).length, lessThan(200));
    });

    test('takes back what a pedal edit did', () async {
      final rig = await boot();
      final first = await rig.add('Overdrive');
      final added = await rig.run(
        const AddPedal(chain: _voice, index: 0, look: 'Wah'),
      );
      expect(rig.lit(_voice), [('Wah', true), ('Overdrive', true)]);
      final removed = await rig.run(
        RemovePedal(chain: _voice, slot: first.slot),
      );
      expect(rig.lit(_voice), [('Wah', true)]);
      final loaded = await rig.run(
        LoadSound(spot: _voice, sound: readyMade.presets.first.id),
      );

      await rig.undo(loaded);
      expect(rig.lit(_voice), [('Wah', true)]);
      await rig.undo(removed);
      expect(rig.lit(_voice), [('Wah', true), ('Overdrive', true)]);
      expect(rig.pedals(_voice).last.slot, first.slot);
      await rig.undo(added);
      expect(rig.lit(_voice), [('Overdrive', true)]);
      // Once.
      expect(
        await rig.run(UndoEdit(added.undo!)),
        _refused(CommandReason.notFound),
      );

      final saved = decodeFxChain(await rig.settings.loadMonitorEffects(0));
      expect(saved.entries.single.slotId, first.slot);
    });

    test('refuses to take back what other hands changed since', () async {
      final rig = await boot();
      final pedal = await rig.add('Overdrive');
      final removed = await rig.run(
        RemovePedal(chain: _voice, slot: pedal.slot),
      );
      expect(
        await rig.bridge.run(UndoEdit(removed.undo!), deviceId: 'tablet'),
        _refused(CommandReason.notFound),
      );
      await rig.undo(removed);

      final off = SetPedalOn(chain: _voice, slot: pedal.slot, on: false);
      final edits = rig.runtime.fxEdits;
      final switched = await rig.run(off);
      edits.setParameter(_voiceChain, pedal.slot, 0, .9);
      expect(
        await rig.run(UndoEdit(switched.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.lit(_voice), [('Overdrive', false)]);

      final added = await rig.run(
        const AddPedal(chain: _voice, index: 1, look: 'Wah'),
      );
      edits.setChainEnabled(_voiceChain, enabled: false);
      expect(
        await rig.run(UndoEdit(added.undo!)),
        _refused(CommandReason.notFound),
      );
      expect(rig.pedals(_voice), hasLength(2));
    });

    test('a knob turned and put back does not stand in the way', () async {
      final rig = await boot();
      final added = await rig.run(
        const AddPedal(chain: _voice, index: 0, look: 'Reverb'),
      );
      final pedal = rig.pedals(_voice).single;
      final index = pedal.controls.first.index;
      final before = rig.knobs(_voice)[pedal.slot]!.values[index]!.setting;
      for (final setting in [.9, before]) {
        await rig.run(
          SetKnob(
            chain: _voice,
            slot: pedal.slot,
            index: index,
            setting: setting,
          ),
        );
      }
      await rig.undo(added);
      expect(rig.pedals(_voice), isEmpty);
    });

    test('a track runs through what it recorded, then its own', () async {
      final rig = await boot();
      await rig.add('Overdrive');
      await rig.run(const SetInputRecords(input: 0, channel: 0, on: true));
      await rig.record(0);
      final run = rig.board('track:0').runs.single;
      expect(run.input, 0);
      expect(run.chains, ['loop:0:0', 'track:0']);
      expect(run.pedals.single.chain, 'loop:0:0');

      await rig.add('Reverb', chain: 'track:0');
      expect(rig.lit('track:0'), [('Overdrive', true), ('Reverb', true)]);
      // The recorded one is in what Stop ends, and so is one beside it.
      final own = rig.looper.trackEffects(0).single;
      expect(own.placement, rig.looper.laneEffects(0, 0).single.placement);

      // A sound takes the place of all of them, in one step.
      final loaded = await rig.run(
        LoadSound(spot: 'track:0', sound: readyMade.presets.first.id),
      );
      expect(loaded, _isDone);
      expect(rig.looper.laneEffects(0, 0), isEmpty);
      expect(
        rig.board('track:0').sound,
        BoardSound(
          id: readyMade.presets.first.id,
          name: readyMade.presets.first.name.trim(),
          changed: false,
        ),
      );
      await rig.undo(loaded);
      expect(rig.lit('track:0'), [('Overdrive', true), ('Reverb', true)]);
    });

    /// A track of two inputs, with a pedal for each and one of its own.
    Future<CompanionRig> twoInputs() async {
      final rig = await boot();
      for (final input in [0, 1]) {
        await rig.run(SetInputRecords(input: input, channel: 0, on: true));
      }
      await rig.record(0);
      await rig.add('Reverb', chain: 'loop:0:0');
      await rig.add('Reverb', chain: 'loop:0:1');
      await rig.add('Overdrive', chain: 'track:0');
      return rig;
    }

    group('moves a pedal', () {
      List<String> looks(CompanionRig rig, String spot) => [
        for (final pedal in rig.pedals(spot)) pedal.look,
      ];

      test('so that as many stand before it as was asked, one step to take '
          'back', () async {
        final rig = await boot();
        final first = await rig.add('Overdrive');
        await rig.add('Wah');
        await rig.add('Reverb');

        final moved = await rig.run(
          MovePedal(chain: _voice, slot: first.slot, to: _voice, index: 2),
        );
        expect(moved, _isDone);
        expect(looks(rig, _voice), ['Wah', 'Reverb', 'Overdrive']);
        expect(rig.pedals(_voice).last.slot, first.slot);
        final saved = decodeFxChain(await rig.settings.loadMonitorEffects(0));
        expect(saved.entries.last.slotId, first.slot);

        await rig.undo(moved);
        expect(looks(rig, _voice), ['Overdrive', 'Wah', 'Reverb']);
      });

      test('to where it is, and has nothing to take back', () async {
        final rig = await boot();
        final pedal = await rig.add('Overdrive');
        expect(
          await rig.run(
            MovePedal(chain: _voice, slot: pedal.slot, to: _voice, index: 0),
          ),
          _ok,
        );
      });

      test('alone out of a rack, as the console does', () async {
        final rig = await boot();
        final sound = (await rig.shelf()).families
            .expand((family) => family.sounds)
            .firstWhere((sound) => sound.looks.length > 3);
        await rig.run(LoadSound(spot: _voice, sound: sound.id));
        final before = rig.looper.monitorEffects(0);
        final [first, ...] = rig.pedals(_voice);
        final to = before.length - 1;

        await rig.run(
          MovePedal(chain: _voice, slot: first.slot, to: _voice, index: to),
        );

        final byConsole = fxMoveEntry(before, first.slot, to);
        expect(
          [
            for (final entry in rig.looper.monitorEffects(0))
              (entry.slotId, entry.rack?.id),
          ],
          [for (final entry in byConsole) (entry.slotId, entry.rack?.id)],
        );
      });

      test('from what an input recorded to what the track adds, and '
          'back', () async {
        final rig = await twoInputs();
        final echo = await rig.add('Echo', chain: 'loop:0:0');
        final before = rig.lit('track:0');

        final moved = await rig.run(
          MovePedal(
            chain: 'loop:0:0',
            slot: echo.slot,
            to: 'track:0',
            index: 1,
          ),
        );
        expect(moved, _isDone);
        expect(
          [
            for (final run in rig.board('track:0').runs)
              [for (final pedal in run.pedals) pedal.look],
          ],
          [
            ['Reverb'],
            ['Reverb'],
            ['Overdrive', 'Echo'],
          ],
        );

        await rig.undo(moved);
        expect(rig.lit('track:0'), before);
      });

      test('that is changed, moved on and taken off before the console '
          'answered', () async {
        final rig = await twoInputs();
        final slot = (await rig.add('Echo', chain: 'loop:0:0')).slot;
        final before = rig.lit('track:0');
        const loop = 'loop:0:0';
        const track = 'track:0';
        final setting = rig
            .shown<KnobsInfo>(StateKeys.knobs(track), boards: {track})
            .pedals[slot]!
            .values[0]!
            .setting;

        final answers = await Future.wait([
          for (final command in [
            MovePedal(chain: loop, slot: slot, to: track, index: 1),
            SetPedalOn(chain: track, slot: slot, on: false),
            SetKnob(chain: track, slot: slot, index: 0, setting: .25),
            MovePedal(chain: track, slot: slot, to: loop, index: 0),
            RemovePedal(chain: loop, slot: slot),
          ])
            rig.run(command),
        ]);

        expect(
          [for (final answer in answers) answer.status],
          [for (final _ in answers) ResultStatus.ok],
        );
        await rig.undo(answers[4]);
        await rig.undo(answers[3]);
        // The app puts a knob back itself.
        await rig.run(
          SetKnob(chain: track, slot: slot, index: 0, setting: setting),
        );
        await rig.undo(answers[1]);
        await rig.undo(answers[0]);
        expect(rig.lit('track:0'), before);
      });
    });

    test('a session that opens meanwhile does not split a sound', () async {
      final rig = await twoInputs();
      final loading = rig.run(const LoadSound(spot: 'track:0', sound: null));
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);

      expect(await loading, _isDone);
      expect(rig.lit('track:0'), isEmpty);
    });

    test('puts nothing of a session into the one opened while it was '
        'saved', () async {
      final store = _SlowStore();
      final rig = await CompanionRig.boot(
        store: store,
        catalogue: TestFxCatalogue(loaded: readyMade),
      );
      await rig.add('Overdrive', chain: 'track:0');
      store.gate = Completer<void>();
      final slot = rig.pedals('track:0').single.slot;
      final removing = rig.run(RemovePedal(chain: 'track:0', slot: slot));
      await rig.until(() => store.waits, what: 'save of the edit');
      await rig.looper.applySession(const SessionRig());
      store.gate!.complete();

      expect(await removing, _refused(CommandReason.notFound));
      expect(rig.pedals('track:0'), isEmpty);
    });

    test('takes a sound back whole, once there is room', () async {
      final rig = await twoInputs();
      final before = rig.lit('track:0');
      final cleared = await rig.run(
        const LoadSound(spot: 'track:0', sound: null),
      );
      var answer = _ok;
      var added = 0;
      for (; answer.status == ResultStatus.ok; added++) {
        answer = await rig.run(
          AddPedal(chain: 'track:${1 + added % 7}', index: 0, look: 'Reverb'),
        );
      }
      expect(answer, _refused(CommandReason.noRoom));

      expect(
        await rig.run(UndoEdit(cleared.undo!)),
        _refused(CommandReason.noRoom),
      );
      expect(rig.lit('track:0'), isEmpty);
      for (var channel = 1; channel <= 3; channel++) {
        await rig.run(LoadSound(spot: 'track:$channel', sound: null));
      }
      await rig.undo(cleared);
      expect(rig.lit('track:0'), before);
    });

    test('a track of two inputs has a cable for each, and theirs', () async {
      final rig = await boot();
      for (final input in [0, 1]) {
        final on = SetInputRecords(input: input, channel: 0, on: true);
        expect(await rig.run(on), _ok);
      }
      await rig.record(0);
      await rig.add('Echo', chain: 'loop:0:1');
      final runs = rig.board('track:0').runs;
      expect(
        [for (final run in runs) (run.input, run.chains.single)],
        [(0, 'loop:0:0'), (1, 'loop:0:1'), (null, 'track:0')],
      );
      expect(runs[1].pedals.single.look, 'Echo');
    });

    for (final (spot, chainOf) in <(String, _ChainOf)>[
      (
        'allTracks',
        (looper) => (looper.allTracksEffects, looper.allTracksChainEnabled),
      ),
      (
        'output:1',
        (looper) => (looper.outputEffects(1), looper.outputChainEnabled(1)),
      ),
    ]) {
      group('on the board of $spot', () {
        Future<CompanionRig> boot({CompanionRig? after}) => CompanionRig.boot(
          catalogue: TestFxCatalogue(loaded: readyMade),
          outputs: 4,
          store: after?.store,
          folder: after?.folder,
        );

        List<LookInfo>? looks(CompanionRig rig) =>
            rig.shown<SharedBoardsInfo>(StateKeys.sharedBoards).looks[spot];

        test('has one cable, of no input', () async {
          final rig = await boot();
          expect(rig.board(spot).runs, [
            BoardRun(chains: [spot], pedals: const []),
          ]);
          expect(looks(rig), isEmpty);
        });

        test('makes each edit, and takes each back', () async {
          final rig = await boot();
          final first = await rig.add('Overdrive', chain: spot);
          final second = await rig.add('Reverb', chain: spot);
          const before = [('Overdrive', true), ('Reverb', true)];
          expect(rig.lit(spot), before);
          expect([
            for (final entry in chainOf(rig.looper).$1) entry.placement,
          ], everyElement(FxPlacement.post));

          final sound = readyMade.presets.first.id;
          for (final (command, after) in [
            (
              AddPedal(chain: spot, index: 1, look: 'Wah'),
              const [('Overdrive', true), ('Wah', true), ('Reverb', true)],
            ),
            (
              RemovePedal(chain: spot, slot: first.slot),
              const [('Reverb', true)],
            ),
            (
              MovePedal(chain: spot, slot: first.slot, to: spot, index: 1),
              const [('Reverb', true), ('Overdrive', true)],
            ),
            (
              SetPedalOn(chain: spot, slot: second.slot, on: false),
              const [('Overdrive', true), ('Reverb', false)],
            ),
            (
              SetEffectsOn(spot: spot, on: false),
              const [('Overdrive', false), ('Reverb', false)],
            ),
            (LoadSound(spot: spot, sound: null), const <(String, bool)>[]),
            (LoadSound(spot: spot, sound: sound), null),
          ]) {
            final answer = await rig.run(command);
            expect(answer, _isDone, reason: '$command');
            if (after == null) {
              expect(rig.board(spot).sound.id, sound);
            } else {
              expect(rig.lit(spot), after, reason: '$command');
            }
            expect(looks(rig), [
              for (final (look, on) in rig.lit(spot))
                LookInfo(look: look, on: on),
            ]);
            await rig.undo(answer);
            expect(rig.lit(spot), before, reason: 'undo of $command');
          }
        });

        test('turns a knob', () async {
          final rig = await boot();
          final PedalInfo(:slot) = await rig.add('Reverb', chain: spot);

          expect(
            await rig.run(
              SetKnob(chain: spot, slot: slot, index: 0, setting: .25),
            ),
            _ok,
          );

          final setting = rig.knobs(spot)[slot]!.values[0]!.setting;
          expect(setting, closeTo(.25, .0001));
        });

        test('keeps its pedals over a restart', () async {
          var rig = await boot();
          final PedalInfo(:slot) = await rig.add('Reverb', chain: spot);
          await rig.add('Overdrive', chain: spot);
          await rig.run(SetPedalOn(chain: spot, slot: slot, on: false));
          await rig.run(SetEffectsOn(spot: spot, on: false));
          await rig.close();

          rig = await boot(after: rig);

          const dark = [('Reverb', false), ('Overdrive', false)];
          expect(rig.lit(spot), dark);
          await rig.run(SetEffectsOn(spot: spot, on: true));
          expect(rig.lit(spot), const [('Reverb', false), ('Overdrive', true)]);
        });

        test('tells the link what the console changes', () async {
          final rig = await boot();
          await rig.add('Reverb', chain: spot);
          final address = spot == 'allTracks'
              ? const FxAddress(stage: FxStage.allTracks)
              : const FxAddress(stage: FxStage.output, index: 1);
          await Future<void>.delayed(const Duration(milliseconds: 100));

          final change = rig.bridge.changes.first;
          rig.runtime.fxEdits.setChainEnabled(address, enabled: false);
          await change.timeout(const Duration(seconds: 5));

          expect(looks(rig), const [LookInfo(look: 'Reverb', on: false)]);
        });
      });
    }

    group('the echoes', () {
      Map<String, Trails> trails(CompanionRig rig) =>
          rig.shown<TrailsInfo>(StateKeys.trails).spots;

      for (final (spot, first) in const [
        // What an input's pedals do goes into the loop.
        (_voice, Trails.off),
        ('track:0', Trails.on),
      ]) {
        test(
          'of $spot ring out after Stop or end there, as one step',
          () async {
            final rig = await CompanionRig.boot();
            expect(trails(rig), isEmpty);
            await rig.add('Delay', chain: spot);
            await rig.add('Reverb', chain: spot);
            expect(trails(rig), {spot: first});

            final on = first != Trails.on;
            final answer = await rig.run(SetTrails(spot: spot, on: on));
            expect(answer, _isDone);
            expect(trails(rig), {spot: on ? Trails.on : Trails.off});

            await rig.undo(answer);
            expect(trails(rig), {spot: first});
          },
        );
      }

      test('of a track are set with those of what it recorded', () async {
        final rig = await CompanionRig.boot(inputs: 1);
        await rig.add('Delay');
        await rig.add('Reverb', chain: 'track:0');
        await rig.record(0);
        expect(trails(rig)['track:0'], Trails.mixed);

        final answer = await rig.run(
          const SetTrails(spot: 'track:0', on: true),
        );
        expect(answer, _isDone);
        expect(trails(rig)['track:0'], Trails.on);
        // The input keeps its own.
        expect(trails(rig)[_voice], Trails.off);

        await rig.undo(answer);
        expect(trails(rig)['track:0'], Trails.mixed);
      });

      test('are never mixed while they are set for the whole board', () async {
        final rig = await CompanionRig.boot();
        await rig.add('Delay');
        await rig.record(0);
        await rig.add('Reverb', chain: 'track:0');
        await rig.run(const SetTrails(spot: 'track:0', on: false));
        final seen = <Trails?>{};
        final states = rig.looper.looperState.listen(
          (_) => seen.add(trails(rig)['track:0']),
        );
        addTearDown(states.cancel);

        expect(
          await rig.run(const SetTrails(spot: 'track:0', on: true)),
          _isDone,
        );
        await rig.until(
          () => seen.contains(Trails.on),
          what: 'the trails that are on',
        );
        expect(seen, isNot(contains(Trails.mixed)));
      });

      test(
        'stay on the whole board when one chain does not take them',
        () async {
          final rig = await CompanionRig.boot();
          await rig.add('Delay');
          await rig.record(0);
          await rig.add('Reverb', chain: 'track:0');
          await rig.run(const SetTrails(spot: 'track:0', on: false));
          expect(trails(rig)['track:0'], Trails.off);

          rig.engine.refusesTrackChains = true;
          expect(
            await rig.run(const SetTrails(spot: 'track:0', on: true)),
            _refused(CommandReason.notReady),
          );
          expect(trails(rig)['track:0'], Trails.off);
        },
      );

      test('have nothing to take back when they are so already', () async {
        final rig = await CompanionRig.boot();
        await rig.add('Delay');

        expect(await rig.run(const SetTrails(spot: _voice, on: false)), _ok);
      });

      for (final spot in ['allTracks', 'output:0', 'loop:0:0', 'input:9', '']) {
        test('cannot be set for "$spot"', () async {
          final rig = await CompanionRig.boot();

          expect(
            await rig.run(SetTrails(spot: spot, on: true)),
            _refused(CommandReason.notFound),
          );
        });
      }
    });

    test('has a board for each output there is, and for no other', () async {
      final rig = await boot();
      expect(rig.shown<SharedBoardsInfo>(StateKeys.sharedBoards).looks.keys, [
        'allTracks',
        'output:0',
      ]);
      expect(
        rig.bridge.view(boards: {'output:1'}, language: 'en', shelf: false),
        isNot(contains(StateKeys.board('output:1'))),
      );
      expect(
        await rig.run(const AddPedal(chain: 'output:1', index: 0, look: 'Wah')),
        _refused(CommandReason.notFound),
      );
    });

    test('a plugin is a box with a name and a switch', () async {
      final rig = await boot();
      const spot = 'track:0';
      rig.looper.setTrackEffects(
        channel: 0,
        effects: const [
          PluginEffect(
            ref: PluginRef(format: PluginFormat.clap, id: 'some.plugin'),
            name: 'Big Room',
            paramValues: {1: .5},
          ),
        ],
      );
      // It looks for the plugin, which outlasts a short test.
      await rig.looper.pluginCatalog.scan();
      final pedal = rig.pedals(spot).single;
      expect(pedal.name, 'Big Room');
      expect(pedal.plugin, isTrue);
      expect(pedal.controls, isEmpty);
      expect(
        await rig.run(SetPedalOn(chain: spot, slot: pedal.slot, on: false)),
        _isDone,
      );
      expect(rig.lit(spot), [('Plugin', false)]);
      expect(
        await rig.run(
          SetKnob(chain: spot, slot: pedal.slot, index: 0, setting: .5),
        ),
        _refused(CommandReason.notFound),
      );
    });

    test('loads what the player saved, as it is now', () async {
      final rig = await boot();
      await rig.saveSounds([_mine('mine-1', 'My voice')]);
      expect((await rig.shelf()).saved, const [
        SoundInfo(
          id: 'mine-1',
          name: 'My voice',
          looks: [
            LookInfo(look: 'Overdrive', on: true),
            LookInfo(look: 'Echo', on: false),
          ],
        ),
      ]);
      expect(
        await rig.run(const LoadSound(spot: _voice, sound: 'mine-1')),
        _isDone,
      );
      expect(
        rig.board(_voice).sound,
        const BoardSound(id: 'mine-1', name: 'My voice', changed: false),
      );
      await rig.run(
        SetPedalOn(
          chain: _voice,
          slot: rig.pedals(_voice).first.slot,
          on: false,
        ),
      );
      expect(rig.board(_voice).sound.changed, isTrue);

      // Saved a moment ago: it loads, and the shelf has it.
      await rig.saveSounds([_mine('mine-2', 'My guitar')]);
      expect(
        await rig.run(const LoadSound(spot: _voice, sound: 'mine-2')),
        _isDone,
      );
      expect(
        await rig.run(const LoadSound(spot: _voice, sound: 'mine-1')),
        _refused(CommandReason.notFound),
      );
      expect((await rig.shelf()).saved.single.name, 'My guitar');
      var wakes = 0;
      final watch = rig.bridge.changes.listen((_) => wakes++);
      addTearDown(watch.cancel);
      await rig.saveSounds([_mine('mine-3', 'My keys')]);
      await rig.until(() => wakes > 0, what: 'word of the new sound');
      expect((await rig.shelf()).saved.single.name, 'My keys');
    });

    group('saves a sound', () {
      Future<CommandAnswer> save(
        CompanionRig rig,
        String name, {
        String spot = _voice,
        String? replacing,
      }) => rig.run(SaveSound(spot: spot, name: name, replacing: replacing));

      test('under a name, which the board has from then on', () async {
        final rig = await boot();
        await rig.add('Overdrive');
        await rig.add('Echo');

        expect(await save(rig, ' My voice '), _ok);

        final saved = rig.runtime.fxPresets.state.single;
        expect(saved.name, 'My voice');
        expect(
          (await rig.shelf()).saved.single,
          SoundInfo(
            id: saved.id,
            name: 'My voice',
            looks: const [
              LookInfo(look: 'Overdrive', on: true),
              LookInfo(look: 'Echo', on: true),
            ],
          ),
        );
        expect(
          rig.board(_voice).sound,
          BoardSound(id: saved.id, name: 'My voice', changed: false),
        );
      });

      test('over one of that name only when the player agreed', () async {
        final rig = await boot();
        await rig.saveSounds([_mine('mine-1', 'My voice')]);
        await rig.add('Reverb');

        expect(await save(rig, 'my voice'), _refused(CommandReason.invalid));
        expect(rig.runtime.fxPresets.state, [_mine('mine-1', 'My voice')]);

        expect(await save(rig, 'my voice', replacing: 'mine-1'), _ok);
        final saved = rig.runtime.fxPresets.state.single;
        expect(saved.id, 'mine-1');
        expect(saved.entries, hasLength(1));
        // By the name it has in the list.
        expect(
          rig.board(_voice).sound,
          const BoardSound(id: 'mine-1', name: 'My voice', changed: false),
        );
      });

      test('with the picture of the ready-made one it was', () async {
        final rig = await boot();
        await rig.run(
          LoadSound(spot: _voice, sound: readyMade.presets.first.id),
        );
        final art = fxSoleRack(rig.looper.monitorEffects(0))!.art;
        expect(art, isNotNull);

        expect(await save(rig, 'My voice'), _ok);

        expect(rig.runtime.fxPresets.state.single.art, art);
      });

      test('and a pedal added before it can still be taken back', () async {
        final rig = await boot();
        final added = await rig.run(
          const AddPedal(chain: _voice, index: 0, look: 'Overdrive'),
        );
        await save(rig, 'My voice');

        await rig.undo(added);

        expect(rig.pedals(_voice), isEmpty);
        expect(rig.runtime.fxPresets.state, hasLength(1));
      });

      test('but does not call another one so that came meanwhile', () async {
        final disk = _SlowStore();
        final rig = await CompanionRig.boot(
          store: disk,
          catalogue: TestFxCatalogue(loaded: readyMade),
        );
        await rig.saveSounds([_mine('mine-1', 'My voice')]);
        await rig.add('Reverb');
        final saved = disk.gate = Completer<void>();

        final saving = save(rig, 'Hall');
        await rig.until(() => disk.waits, what: 'the save');
        await rig.run(const LoadSound(spot: _voice, sound: 'mine-1'));
        saved.complete();

        expect(await saving, _ok);
        expect(rig.board(_voice).sound.name, 'My voice');
      });

      test('not without pedals, a name or a place', () async {
        final rig = await boot();
        expect(await save(rig, 'Empty'), _refused(CommandReason.invalid));
        await rig.add('Reverb');
        expect(await save(rig, ' '), _refused(CommandReason.invalid));
        expect(
          await save(rig, 'Lost', spot: 'input:9'),
          _refused(CommandReason.notFound),
        );
        expect(rig.runtime.fxPresets.state, isEmpty);
      });

      test('and says so when the disk is full', () async {
        final disk = FullDisk();
        final rig = await CompanionRig.boot(
          store: disk,
          catalogue: TestFxCatalogue(loaded: readyMade),
        );
        await rig.saveSounds([_mine('mine-1', 'My voice')]);
        await rig.add('Reverb');
        disk.full = true;

        const failed = CommandAnswer.failed(CommandReason.notSaved);
        expect(await save(rig, 'Hall'), failed);
        expect(
          await rig.run(
            const RenameSound(spot: _voice, sound: 'mine-1', name: 'Hall'),
          ),
          failed,
        );
        expect(await rig.run(const DeleteSound('mine-1')), failed);

        expect(rig.runtime.fxPresets.state.single.name, 'My voice');
        expect(rig.board(_voice).sound.name, isNull);
      });
    });

    group('renames a sound', () {
      const rename = RenameSound(
        spot: _voice,
        sound: 'mine-1',
        name: 'Big voice',
      );

      test('and the board that has it', () async {
        final rig = await boot();
        await rig.saveSounds([_mine('mine-1', 'My voice')]);
        await rig.run(const LoadSound(spot: _voice, sound: 'mine-1'));

        expect(await rig.run(rename), _ok);

        expect(rig.runtime.fxPresets.state.single.name, 'Big voice');
        expect(
          rig.board(_voice).sound,
          const BoardSound(id: 'mine-1', name: 'Big voice', changed: false),
        );
      });

      test('and leaves a board that has another one', () async {
        final rig = await boot();
        await rig.saveSounds([_mine('mine-1', 'My voice'), _mine('m2', 'Two')]);
        await rig.run(const LoadSound(spot: _voice, sound: 'm2'));

        expect(await rig.run(rename), _ok);

        expect(rig.board(_voice).sound.name, 'Two');
      });

      test('over another one only when the player agreed', () async {
        final rig = await boot();
        await rig.saveSounds([
          _mine('mine-1', 'My voice'),
          _mine('mine-2', 'Big voice'),
        ]);

        expect(await rig.run(rename), _refused(CommandReason.invalid));
        expect(rig.runtime.fxPresets.state, hasLength(2));

        expect(
          await rig.run(
            const RenameSound(
              spot: _voice,
              sound: 'mine-1',
              name: 'Big voice',
              replacing: 'mine-2',
            ),
          ),
          _ok,
        );
        expect(rig.runtime.fxPresets.state.single.id, 'mine-1');
      });

      test('only when it is there and gets a name', () async {
        final rig = await boot();
        expect(await rig.run(rename), _refused(CommandReason.notFound));
        await rig.saveSounds([_mine('mine-1', 'My voice')]);
        expect(
          await rig.run(
            const RenameSound(spot: _voice, sound: 'mine-1', name: ' '),
          ),
          _refused(CommandReason.invalid),
        );
      });
    });

    group('deletes a sound', () {
      test('and its board keeps the pedals, until it is back', () async {
        final rig = await boot();
        final sounds = [_mine('mine-1', 'My voice'), _mine('m2', 'Two')];
        await rig.saveSounds(sounds);
        await rig.run(const LoadSound(spot: _voice, sound: 'mine-1'));
        final loaded = rig.board(_voice);

        final deleted = await rig.run(const DeleteSound('mine-1'));

        expect(deleted, _isDone);
        expect(rig.runtime.fxPresets.state, [sounds.last]);
        expect(rig.board(_voice).sound.id, isNull);
        expect(rig.pedals(_voice), hasLength(2));

        await rig.undo(deleted);
        expect(rig.runtime.fxPresets.state, sounds);
        expect(rig.board(_voice), loaded);
      });

      test('and has it back in its place among the others', () async {
        final rig = await boot();
        final sounds = [
          _mine('m1', 'One'),
          _mine('m2', 'Two'),
          _mine('m3', 'Three'),
        ];
        await rig.saveSounds(sounds);

        await rig.undo(await rig.run(const DeleteSound('m2')));

        expect(rig.runtime.fxPresets.state, sounds);
      });

      test('and says so when it cannot be put back, until it can', () async {
        final disk = FullDisk();
        final rig = await CompanionRig.boot(
          store: disk,
          catalogue: TestFxCatalogue(loaded: readyMade),
        );
        await rig.saveSounds([_mine('mine-1', 'My voice')]);
        final deleted = await rig.run(const DeleteSound('mine-1'));

        disk.full = true;
        expect(
          await rig.run(UndoEdit(deleted.undo!)),
          const CommandAnswer.failed(CommandReason.notSaved),
        );
        expect(rig.runtime.fxPresets.state, isEmpty);

        disk.full = false;
        await rig.undo(deleted);
        expect(rig.runtime.fxPresets.state.single.id, 'mine-1');
      });

      test(
        'and a rename that waited for it finds none, and loses no other',
        () async {
          final disk = _SlowStore();
          final rig = await CompanionRig.boot(
            store: disk,
            catalogue: TestFxCatalogue(loaded: readyMade),
          );
          final other = _mine('m2', 'Two');
          await rig.saveSounds([_mine('mine-1', 'My voice'), other]);
          await rig.run(const LoadSound(spot: _voice, sound: 'mine-1'));
          final gate = disk.gate = Completer<void>();
          final deleting = rig.run(const DeleteSound('mine-1'));
          await rig.until(() => disk.waits, what: 'the delete');
          final renaming = rig.run(
            const RenameSound(
              spot: _voice,
              sound: 'mine-1',
              name: 'Two',
              replacing: 'm2',
            ),
          );
          gate.complete();
          expect((await deleting).status, ResultStatus.ok);
          expect(
            await renaming,
            const CommandAnswer.refused(CommandReason.notFound),
          );
          expect(rig.runtime.fxPresets.state, [other]);
          expect(rig.board(_voice).sound.name, 'My voice');
        },
      );

      test('for good once another one has its name', () async {
        final rig = await boot();
        await rig.saveSounds([_mine('mine-1', 'My voice')]);
        final deleted = await rig.run(const DeleteSound('mine-1'));
        await rig.saveSounds([_mine('mine-2', 'My voice')]);

        expect(
          await rig.run(UndoEdit(deleted.undo!)),
          _refused(CommandReason.notFound),
        );
      });

      test('only when it is there', () async {
        final rig = await boot();
        expect(
          await rig.run(const DeleteSound('mine-1')),
          _refused(CommandReason.notFound),
        );
      });
    });

    test('loads no sound once the console shuts down', () async {
      final rig = await boot();
      await rig.saveSounds([_mine('mine-1', 'My voice')]);
      // It is looked for, and the last save begins.
      final loading = rig.run(const LoadSound(spot: _voice, sound: 'mine-1'));
      rig.runtime.power.shutDown(
        const PowerSnapshot(),
        save: () async => throw StateError('full'),
      );
      expect(await loading, _refused(CommandReason.notReady));
      expect(rig.pedals(_voice), isEmpty);
    });

    test('has a shelf without the ready-made sounds', () async {
      final rig = await CompanionRig.boot(
        catalogue: TestFxCatalogue(failure: StateError('no assets')),
      );
      final shelf = await rig.shelf();
      expect(shelf.families, isEmpty);
      expect(shelf.groups, isNotEmpty);
      expect(rig.log.lines, ['E companion ready-made sounds']);
    });

    test('shows no pedal that the console only tries out', () async {
      final rig = await boot();
      final edits = rig.runtime.fxEdits;
      await rig.add('Overdrive');
      final trial = edits.addition(
        _voiceChain,
        const FxModuleChoice('Reverb'),
        placement: FxPlacement.pre,
      )!;
      await edits.playTrial(_voiceChain, trial);
      expect(rig.looper.monitorEffects(0), hasLength(2));
      expect(rig.lit(_voice), [('Overdrive', true)]);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      final change = rig.bridge.changes.first;
      await edits.keepTrial(_voiceChain, trial.trial, groupId: trial.groupId);
      await change.timeout(const Duration(seconds: 5));
      expect(rig.lit(_voice), [('Overdrive', true), ('Reverb', true)]);
    });

    test('refuses what is not there or not possible', () async {
      final rig = await boot();
      final slot = (await rig.add('Reverb')).slot;
      for (final (command, reason) in [
        (
          const AddPedal(chain: 'input:7', index: 0, look: 'Wah'),
          CommandReason.notFound,
        ),
        (
          const AddPedal(chain: 'loop:0:0', index: 0, look: 'Wah'),
          CommandReason.notFound,
        ),
        (
          const AddPedal(chain: 'somewhere', index: 0, look: 'Wah'),
          CommandReason.notFound,
        ),
        (
          const AddPedal(chain: _voice, index: 0, look: 'Toaster'),
          CommandReason.notFound,
        ),
        (
          const AddPedal(chain: _voice, index: 2, look: 'Wah'),
          CommandReason.invalid,
        ),
        (
          const AddPedal(chain: _voice, index: -1, look: 'Wah'),
          CommandReason.invalid,
        ),
        (
          const RemovePedal(chain: _voice, slot: 'gone'),
          CommandReason.notFound,
        ),
        (
          const MovePedal(chain: _voice, slot: 'gone', to: _voice, index: 0),
          CommandReason.notFound,
        ),
        // A chain of another board.
        (
          MovePedal(chain: _voice, slot: slot, to: 'input:1', index: 0),
          CommandReason.notFound,
        ),
        (
          MovePedal(chain: _voice, slot: slot, to: _voice, index: 1),
          CommandReason.invalid,
        ),
        (
          MovePedal(chain: _voice, slot: slot, to: _voice, index: -1),
          CommandReason.invalid,
        ),
        (
          const SetPedalOn(chain: 'track:0', slot: 'gone', on: true),
          CommandReason.notFound,
        ),
        (
          SetPedalOn(chain: 'input:1', slot: slot, on: false),
          CommandReason.notFound,
        ),
        (
          SetKnob(chain: _voice, slot: slot, index: 31, setting: .5),
          CommandReason.notFound,
        ),
        (
          SetKnob(chain: _voice, slot: slot, index: 0, setting: 1.1),
          CommandReason.invalid,
        ),
        (
          SetKnob(chain: _voice, slot: slot, index: 0, setting: double.nan),
          CommandReason.invalid,
        ),
        (const LoadSound(spot: _voice, sound: 'gone'), CommandReason.notFound),
        (
          const LoadSound(spot: 'loop:0:0', sound: null),
          CommandReason.notFound,
        ),
        (
          const SetEffectsOn(spot: 'track:8', on: false),
          CommandReason.notFound,
        ),
        (const UndoEdit('fx-99'), CommandReason.notFound),
      ]) {
        expect(await rig.run(command), _refused(reason), reason: '$command');
      }
      expect(rig.lit(_voice), [('Reverb', true)]);
    });

    test('refuses every change while a session loads', () async {
      final rig = await boot();
      final slot = (await rig.add('Reverb')).slot;
      final off = await rig.run(
        SetPedalOn(chain: _voice, slot: slot, on: false),
      );
      rig.runtime.fxPersistence.reserveSessionLoad();
      addTearDown(rig.runtime.fxPersistence.cancelSessionLoad);
      for (final command in [
        SetPedalOn(chain: _voice, slot: slot, on: true),
        SetKnob(chain: _voice, slot: slot, index: 0, setting: .5),
        const AddPedal(chain: _voice, index: 0, look: 'Wah'),
        RemovePedal(chain: _voice, slot: slot),
        MovePedal(chain: _voice, slot: slot, to: _voice, index: 0),
        SwapPedal(chain: _voice, slot: slot, look: 'Wah'),
        CopyPedal(chain: _voice, slot: slot, to: 'track:0'),
        ResetPedal(chain: _voice, slot: slot),
        SetPedalOnBeat(chain: _voice, slot: slot, onBeat: true),
        const LoadSound(spot: _voice, sound: null),
        const SetEffectsOn(spot: _voice, on: false),
        UndoEdit(off.undo!),
      ]) {
        expect(await rig.run(command), _refused(CommandReason.sessionBusy));
      }
      expect(rig.lit(_voice), [('Reverb', false)]);
    });
  });
}
