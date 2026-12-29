import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/visualizer/application/readout_pedal_facts.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));
  const names = ['GUITAR', 'BOOM', 'RC20', 'VOX', 'LEAD', '', '', ''];

  ReadoutPedals? of(InteractionMode mode, {int bank = 0}) => readoutPedalsOf(
    l10n,
    inputName: (input) => 'Input ${input + 1}',
    mode: mode,
    bank: bank,
    trackNames: names,
    selected: (channel: 0, undoAlone: true, redoAlone: true),
  );

  ReadoutPedal pedal(ReadoutPedals pedals, String button) =>
      pedals.pedals.singleWhere((pedal) => pedal.button == button);

  group('readoutPedalsOf', () {
    test('words Mixer mode, and marks what differs from Tracks', () {
      final mixer = of(InteractionMode.mixer)!;
      expect(mixer.title, 'MIXER MODE');
      expect(mixer.help, l10n.readoutPedalHelpMixer);
      expect(
        [for (final p in mixer.pedals) p.button],
        [
          'clear',
          'bank',
          'undo',
          'mode',
          'track1',
          'track2',
          'track3',
          'track4',
        ],
      );
      expect(pedal(mixer, 'undo').job, 'Volume −');
      expect(pedal(mixer, 'clear').job, 'Volume +');
      expect(pedal(mixer, 'bank').job, 'Tracks 5–8');
      expect(pedal(mixer, 'track1').job, 'Select GUITAR');
      expect(pedal(mixer, 'track1').name, 'Track 1');
      expect(pedal(mixer, 'mode').job, 'Exit');
      expect(pedal(mixer, 'mode').exit, isTrue);
      expect(mixer.pedals.every((p) => p.differs), isTrue);
    });

    test("Mixer follows its own page, not the tracks' bank", () {
      ReadoutPedals mixer(FootMixerSelection selection) => readoutPedalsOf(
        l10n,
        inputName: (input) => 'Input ${input + 1}',
        mode: InteractionMode.mixer,
        bank: 0,
        trackNames: names,
        selected: (channel: 0, undoAlone: true, redoAlone: true),
        mixer: selection,
        mixerInput: (slot) => slot == 0 ? 'MIC' : null,
      )!;

      final tracks = mixer(const FootMixerSelection(page: 1));
      expect(pedal(tracks, 'track1').name, 'Track 5');
      expect(pedal(tracks, 'track1').job, 'Select LEAD');
      expect(pedal(tracks, 'bank').job, 'Tracks 1–4');

      final inputs = mixer(
        const FootMixerSelection(domain: FootMixerDomain.inputs, page: 1),
      );
      expect(pedal(inputs, 'track1').name, 'Track 1');
      expect(pedal(inputs, 'track1').job, 'Select MIC');
      expect(pedal(inputs, 'track2').job, isEmpty);
      expect(pedal(inputs, 'bank').job, l10n.footSessionsNextPage);
    });

    test('names the track pedals by the bank they reach', () {
      final fade = of(InteractionMode.fade, bank: 1)!;
      expect(pedal(fade, 'track1').name, 'Track 5');
      expect(pedal(fade, 'track1').job, 'Fade LEAD');
    });

    test('Tracks differs from nothing, and Mute only on its track '
        'pedals', () {
      expect(of(InteractionMode.record)!.pedals.any((p) => p.differs), isFalse);
      final mute = of(InteractionMode.mute)!;
      expect(
        [
          for (final p in mute.pedals)
            if (p.differs) p.button,
        ],
        ['track1', 'track2', 'track3', 'track4'],
      );
      expect(mute.title, 'MUTE MODE');
      expect(of(InteractionMode.record)!.title, 'TRACKS MODE');
      expect(
        readoutPedalsOf(
          lookupAppLocalizations(const Locale('es')),
          inputName: (input) => 'Input ${input + 1}',
          mode: InteractionMode.mute,
          bank: 0,
          trackNames: names,
          selected: (channel: 0, undoAlone: true, redoAlone: true),
        )!.title,
        'MODO SILENCIAR',
      );
      expect(pedal(mute, 'mode').exit, isFalse);
    });

    test('Divide: Undo keeps the first half and Clear the last', () {
      final divide = of(InteractionMode.divide)!;
      expect(pedal(divide, 'undo').job, l10n.footLengthFirstHalf);
      expect(pedal(divide, 'clear').job, l10n.footLengthLastHalf);
    });

    test('a pedal with no job in the mode has an empty one', () {
      final reverse = of(InteractionMode.reverse)!;
      expect(pedal(reverse, 'undo').job, isEmpty);
      expect(pedal(reverse, 'track2').job, 'Reverse BOOM');
    });

    test('FX says what the stage says: the next action of each pedal', () {
      final looper = LooperState(
        tracks: [
          Track(effects: [BuiltInEffect(type: TrackEffectType.drive)]),
          Track(
            channel: 1,
            chainEnabled: false,
            effects: [BuiltInEffect(type: TrackEffectType.delay)],
          ),
          const Track(channel: 2),
        ],
      );
      final fx = readoutPedalsOf(
        l10n,
        inputName: (input) => 'Input ${input + 1}',
        mode: InteractionMode.fx,
        bank: 0,
        trackNames: names,
        selected: (channel: 0, undoAlone: true, redoAlone: true),
        fx: projectFootFx(
          const ControlState(mode: InteractionMode.fx),
          looper,
          chainAt: (_) => null,
        ),
      )!;
      expect(pedal(fx, 'track1').job, 'Turn chain off');
      expect(pedal(fx, 'track2').job, 'Turn chain on');
      expect(pedal(fx, 'track3').job, isEmpty);
      expect(pedal(fx, 'bank').job, 'Tracks 5–8');
      expect(pedal(fx, 'clear').job, isEmpty);
      // Undo keeps its job.
      expect(pedal(fx, 'undo').differs, isFalse);
    });

    test("FX's Inputs name each pedal's input, and Bank the next page "
        '(SEG-298)', () {
      const first = FxAddress(stage: FxStage.input);
      final fx = readoutPedalsOf(
        l10n,
        inputName: (input) => 'MIC $input',
        mode: InteractionMode.fx,
        bank: 1,
        trackNames: names,
        selected: (channel: 0, undoAlone: true, redoAlone: true),
        fx: projectFootFx(
          const ControlState(
            mode: InteractionMode.fx,
            activeBank: 1,
            footFx: FootMixerSelection(domain: FootMixerDomain.inputs),
            fxSwitches: {
              PedalButton.track1: (
                lit: true,
                stale: false,
                press: (on: true, sounds: true),
                hold: null,
              ),
            },
          ),
          const LooperState(status: EngineStatus(inputChannels: 2)),
          chainAt: (at) =>
              at == first ? [BuiltInEffect(type: TrackEffectType.drive)] : null,
        ),
      )!;
      expect(pedal(fx, 'track1').name, 'Track 1');
      expect(pedal(fx, 'track1').job, 'Turn MIC 0 chain off');
      expect(pedal(fx, 'track2').job, isEmpty);
      expect(pedal(fx, 'bank').job, l10n.footSessionsNextPage);
      expect(fx.help, l10n.readoutPedalHelpFxInputs);
    });

    test('Speed sets the factors', () {
      final speed = of(InteractionMode.speed)!;
      expect(pedal(speed, 'undo').job, l10n.footSpeedNormal);
      expect(pedal(speed, 'track4').job, l10n.footSpeedEightfold);
    });

    test('Tempo names each pedal, and its help says the holds', () {
      final tempo = of(InteractionMode.tempo)!;
      expect(pedal(tempo, 'undo').job, l10n.stageTempoSlower);
      expect(pedal(tempo, 'clear').job, l10n.stageTempoFaster);
      expect(pedal(tempo, 'track1').job, l10n.loopTempoTap);
      expect(pedal(tempo, 'track2').job, l10n.loopTempoHearClick);
      expect(pedal(tempo, 'track3').job, l10n.loopTempoCountIn);
      expect(pedal(tempo, 'track4').job, l10n.stageTempoHalf);
      expect(pedal(tempo, 'bank').job, isEmpty);
      expect(tempo.help, contains('hold Clear'));
    });

    test('Transpose steps the picked tracks', () {
      final transpose = of(InteractionMode.transpose)!;
      expect(pedal(transpose, 'undo').job, l10n.footTransposeDown);
      expect(pedal(transpose, 'clear').job, l10n.footTransposeUp);
      expect(pedal(transpose, 'track1').job, startsWith('Select '));
    });

    test('Quantize steps the picked tracks (SEG-306)', () {
      final quantize = of(InteractionMode.quantize)!;
      expect(pedal(quantize, 'undo').job, l10n.footQuantizeCoarser);
      expect(pedal(quantize, 'clear').job, l10n.footQuantizeFiner);
      expect(pedal(quantize, 'track1').job, startsWith('Select '));
    });

    test("Custom's Stop, Undo and Rec/Play name the selected track "
        '(SEG-167)', () {
      ReadoutPedals custom(int selected) => readoutPedalsOf(
        l10n,
        inputName: (input) => 'Input ${input + 1}',
        mode: InteractionMode.custom,
        bank: 0,
        trackNames: names,
        selected: (channel: selected, undoAlone: true, redoAlone: true),
        pedalSetup: PedalSetup.fresh
            .withCustom(
              PedalButton.track1,
              bank: 0,
              pair: const ControlGesturePair(
                press: CommandAction(ControlCommand.stop),
              ),
            )
            .withCustom(
              PedalButton.track2,
              bank: 0,
              pair: const ControlGesturePair(
                press: CommandAction(ControlCommand.recordPlay),
              ),
            ),
      )!;
      expect(pedal(custom(0), 'track1').job, 'Stop GUITAR');
      expect(pedal(custom(1), 'track1').job, 'Stop BOOM');
      expect(pedal(custom(1), 'track2').job, 'Rec/Play BOOM');
      final undo = pedal(custom(1), 'undo');
      expect(undo.job, 'Undo BOOM');
      expect(undo.differs, isFalse, reason: 'as in Tracks');
    });

    test('there are none in Tuner mode', () {
      expect(of(InteractionMode.tuner), isNull);
    });

    test('every other mode has a title, a line and eight pedals', () {
      for (final mode in InteractionMode.values) {
        if (mode == InteractionMode.tuner) continue;
        final pedals = of(mode)!;
        expect(pedals.title, isNotEmpty, reason: mode.name);
        expect(pedals.help, isNotEmpty, reason: mode.name);
        expect(pedals.pedals, hasLength(8), reason: mode.name);
      }
    });
  });

  test('readoutModeToneOf gives each mode its chip colour family', () {
    expect(readoutModeToneOf(InteractionMode.record), ReadoutModeTone.tracks);
    expect(readoutModeToneOf(InteractionMode.mute), ReadoutModeTone.tracks);
    expect(readoutModeToneOf(InteractionMode.fx), ReadoutModeTone.fx);
    expect(readoutModeToneOf(InteractionMode.custom), ReadoutModeTone.custom);
    expect(readoutModeToneOf(InteractionMode.mixer), ReadoutModeTone.mixer);
    for (final mode in [
      InteractionMode.fade,
      InteractionMode.reverse,
      InteractionMode.speed,
      InteractionMode.tempo,
      InteractionMode.transpose,
      InteractionMode.quantize,
      InteractionMode.bounce,
      InteractionMode.backing,
      InteractionMode.peel,
      InteractionMode.tuner,
      InteractionMode.multiply,
      InteractionMode.divide,
      InteractionMode.sessions,
    ]) {
      expect(readoutModeToneOf(mode), ReadoutModeTone.tool, reason: mode.name);
    }
    expect(of(InteractionMode.fx)!.tone, ReadoutModeTone.fx);
  });
}
