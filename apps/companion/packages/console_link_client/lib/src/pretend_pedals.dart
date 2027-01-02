import 'dart:math' as math;

import 'package:companion_protocol/companion_protocol.dart';
import 'package:equatable/equatable.dart';

/// A control of a [PretendPedalKind]: its place in the console's own list, its
/// name, where it stands at first, and what it says.
class PretendControl {
  /// Creates a [PretendControl] that goes from [_low] to [_high].
  const new(
    this.index,
    this.label,
    this.rest, [
    this._low = 0,
    this._high = 100,
    this._unit = '%',
  ]) : choices = null,
       free = null,
       face = true;

  /// Creates a [PretendControl] with a few positions.
  const new choice(
    this.index,
    this.label,
    this.rest,
    List<String> this.choices, {
    this.free,
  }) : _low = 0,
       _high = 0,
       _unit = '',
       face = true;

  /// Creates a [PretendControl] that is not drawn on the pedal.
  const new hidden(
    this.index,
    this.label,
    this.rest, [
    this._low = 0,
    this._high = 100,
    this._unit = '%',
  ]) : choices = null,
       free = null,
       face = false;

  /// `PedalControl.index`.
  final int index;

  /// Its name, in English.
  final String label;

  /// `PedalControl.rest`.
  final double rest;

  /// The names of its positions, in English, or null when it turns freely.
  final List<String>? choices;

  /// What takes its place when the pedal does not follow the beat, for a note
  /// that can also be a time.
  final PretendControl? free;

  /// Whether it is drawn on the pedal.
  final bool face;

  final double _low;
  final double _high;
  final String _unit;

  /// Where it stands when it is turned to [setting].
  double settle(double setting) => switch (choices) {
    final choices? =>
      (setting * (choices.length - 1)).round() / (choices.length - 1),
    null => setting,
  };

  /// What it says at [setting].
  String textAt(double setting) {
    if (choices case final choices?) {
      return choices[(setting * (choices.length - 1)).round()];
    }
    // Times and frequencies turn by ratio, the rest evenly.
    final value = _unit == 'Hz' || _unit == 'ms'
        ? _low * math.pow(_high / _low, setting)
        : _low + (_high - _low) * setting;
    return switch (_unit) {
      'Hz' when value >= 1000 => '${(value / 1000).toStringAsFixed(1)} kHz',
      'ms' when value >= 1000 => '${(value / 1000).toStringAsFixed(1)} s',
      'dB' => '${value.toStringAsFixed(1)} dB',
      's' => '${value.toStringAsFixed(1)} s',
      '%' => '${value.round()}%',
      final unit => '${value.round()} $unit',
    };
  }
}

/// A kind of pedal.
class PretendPedalKind {
  /// Creates a [PretendPedalKind].
  const new(this.look, this.controls);

  /// The name of its drawing, which is its English name too.
  final String look;

  /// Its controls.
  final List<PretendControl> controls;
}

/// A pedal on a cable.
class PretendPedal extends Equatable {
  /// Creates a [PretendPedal].
  const new({
    required this.slot,
    required this.kind,
    required this.on,
    required this.settings,
    this._followsBeat = true,
  });

  /// A new pedal as it comes.
  new fresh(this.slot, this.kind, {this.on = true})
    : _followsBeat = true,
      settings = {
        for (final control in _controlsOf(kind)) ...{
          control.index: control.rest,
          if (control.free case final free?) free.index: free.rest,
        },
      };

  /// `PedalInfo.slot`.
  final String slot;

  /// Its key in [kPretendPedals], or the name of a hosted plugin.
  final String kind;

  /// Whether it is switched on.
  final bool on;

  /// Where its controls stand, by [PretendControl.index].
  final Map<int, double> settings;

  final bool _followsBeat;

  /// The controls of its kind, as it runs now.
  List<PretendControl> get controls => [
    for (final control in _controlsOf(kind))
      if (_followsBeat) control else control.free ?? control,
  ];

  /// `PedalSettings.onBeat`.
  bool? get onBeat => _controlsOf(kind).any((control) => control.free != null)
      ? _followsBeat
      : null;

  /// The same pedal, set as it comes.
  PretendPedal reset() => .fresh(slot, kind, on: on);

  static List<PretendControl> _controlsOf(String kind) =>
      kPretendPedals[kind]?.controls ?? const [];

  /// For the small pictures.
  LookInfo get look => LookInfo(look: _look, on: on);

  String get _look => kPretendPedals[kind]?.look ?? 'Plugin';

  /// The same pedal, switched or turned, or a copy of it at [slot].
  PretendPedal copyWith({
    String? slot,
    bool? on,
    Map<int, double>? settings,
    bool? onBeat,
  }) => PretendPedal(
    slot: slot ?? this.slot,
    kind: kind,
    on: on ?? this.on,
    settings: settings ?? this.settings,
    followsBeat: onBeat ?? _followsBeat,
  );

  /// What the app is told of it in [language], on [chain].
  PedalInfo info(String chain, String language) {
    final kind = kPretendPedals[this.kind];
    return PedalInfo(
      slot: slot,
      chain: chain,
      look: _look,
      name: pretendText(kind?.look ?? this.kind, language),
      plugin: kind == null,
      controls: [
        for (final control in controls)
          PedalControl(
            index: control.index,
            label: pretendText(control.label, language),
            rest: control.rest,
            face: control.face,
            choices: control.choices
                ?.map((choice) => pretendText(choice, language))
                .toList(),
          ),
      ],
    );
  }

  /// Where its controls stand, for the app, in [language].
  PedalSettings knobs(String language) => PedalSettings(
    on: on,
    values: {
      for (final control in controls)
        if (settings[control.index]! case final setting)
          control.index: KnobValue(
            setting,
            pretendText(control.textAt(setting), language),
          ),
    },
    onBeat: onBeat,
  );

  @override
  List<Object?> get props => [slot, kind, on, settings, _followsBeat];
}

const List<String> _notes = [
  '1/1',
  '1/2',
  '1/2T',
  '1/4D',
  '1/4',
  '1/4T',
  '1/8D',
  '1/8',
  '1/8T',
  '1/16D', //
  '1/16', '1/16T', '1/32', '1/32T',
];

const List<String> _keys = [
  'C', 'C♯', 'D', 'D♯', 'E', 'F', 'F♯', 'G', 'G♯', 'A', 'A♯', 'B', //
];

/// The pedals of the console, with where their knobs stand at first, by a short
/// key.
const Map<String, PretendPedalKind> kPretendPedals = {
  'overdrive': PretendPedalKind('Overdrive', [
    PretendControl(0, 'Drive', 0.09),
    PretendControl(1, 'Tone', 0.5),
    PretendControl.hidden(2, 'Level', 0.5, 0, 12, 'dB'),
  ]),
  'dist': PretendPedalKind('Distortion', [
    PretendControl(0, 'Drive', 0.068),
    PretendControl(1, 'Tone', 1),
  ]),
  'amp': PretendPedalKind('Amp', [
    PretendControl(0, 'Drive', 0.18),
    PretendControl(1, 'Bass', 0.55),
    PretendControl(2, 'Treble', 0.47),
    PretendControl(3, 'Modern', 0.5),
    PretendControl.choice(4, 'Cabinet', 0.5, [
      'D.I.', 'Brit', '1x8"', '1x12"', '2x10"', '2x12"', '4x10"', '4x12"', //
      '1x15"',
    ]),
  ]),
  'degrade': PretendPedalKind('Degrade', [
    PretendControl(0, 'Frequency', 0.296, 500, 50000, 'Hz'),
    PretendControl(1, 'Filter', 0.792),
    PretendControl(2, 'Mix', 0.481),
  ]),
  'reverb': PretendPedalKind('Reverb', [
    PretendControl(0, 'Length', 0.25, 0.4, 20, 's'),
    PretendControl(1, 'Mix', 0.233),
    PretendControl.choice(2, 'Room', 0.5, ['Room', 'Hall', 'Plate']),
    PretendControl(4, 'Lo/Hi', 0.771),
    PretendControl(5, 'Tail', 0.3),
    PretendControl(6, 'Density', 1),
  ]),
  'spring': PretendPedalKind('Spring reverb', [
    PretendControl(0, 'Time', 0, 1000, 10000, 'ms'),
    PretendControl(1, 'Mix', 0.284),
  ]),
  'ambience': PretendPedalKind('Ambience', [
    PretendControl(0, 'Decay', 0.162, 0.4, 20, 's'),
    PretendControl(1, 'Volume', 0.547),
    PretendControl(2, 'Mix', 0.277),
  ]),
  'dubverb': PretendPedalKind('Dub reverb', [
    PretendControl(0, 'Decay', 0.537, 0.4, 20, 's'),
    PretendControl(1, 'Volume', 0.441),
  ]),
  'delay': PretendPedalKind('Delay', [
    PretendControl.choice(
      0,
      'Time',
      7 / 13,
      _notes,
      free: PretendControl(10, 'Time', 0.7, 1, 2000, 'ms'),
    ),
    PretendControl(1, 'Feedback', 0.35),
    PretendControl(2, 'Mix', 0.232),
    PretendControl(4, 'Frequency', 0.25, 100, 10000, 'Hz'),
  ]),
  'dub': PretendPedalKind('Dub delay', [
    PretendControl.choice(0, 'Time', 6 / 13, _notes),
    PretendControl(1, 'Feedback', 0.81),
    PretendControl(5, 'Damping', 0.36),
    PretendControl(6, 'L/R ratio', 0),
  ]),
  'echo': PretendPedalKind('Echo', [
    PretendControl(0, 'Time', 0.8, 1, 1000, 'ms'),
    PretendControl(1, 'Feedback', 0.5),
    PretendControl(2, 'Mix', 0.35),
  ]),
  'chorus': PretendPedalKind('Chorus', [
    PretendControl(0, 'Rate', 0.45),
    PretendControl(1, 'Depth', 0.21),
    PretendControl(2, 'Mix', 0.5),
  ]),
  'mod': PretendPedalKind('Modulation', [
    PretendControl(0, 'Rate', 0.38),
    PretendControl(1, 'Depth', 0.259),
    PretendControl(2, 'Mix', 0.111),
    PretendControl.choice(3, 'Mode', 0, ['Chorus', 'Phaser', 'Flanger']),
  ]),
  'tremolo': PretendPedalKind('Tremolo', [
    PretendControl(0, 'Rate', 0.3),
    PretendControl(1, 'Depth', 0.7),
  ]),
  'pumper': PretendPedalKind('Pumper', [
    PretendControl.choice(0, 'Rate', 7 / 13, _notes),
    PretendControl(1, 'Depth', 0.974),
  ]),
  'slicer': PretendPedalKind('Slicer', [
    PretendControl.choice(0, 'Pattern', 0, ['AABB', 'ABCC', 'AACD', 'ABC_']),
    PretendControl.choice(1, 'Step', 0.5, ['1/4', '1/8', '1/16']),
    PretendControl(2, 'Mix', 0.748),
  ]),
  'doubler': PretendPedalKind('Doubler', [
    PretendControl(0, 'Mix', 1),
    PretendControl(1, 'Separation', 0.557),
  ]),
  'octaves': PretendPedalKind('Octaver', [
    PretendControl.choice(0, 'High mode', 0, ['Off', 'On']),
    PretendControl(1, 'Octave 1', 1),
    PretendControl(2, 'Mix', 1),
    PretendControl(3, 'Octave 2', 0),
  ]),
  'pitch': PretendPedalKind('Pitch shift', [
    PretendControl(0, 'Shift', 0.5, -12, 12, 'st'),
    PretendControl(1, 'Mix', 1),
  ]),
  'harmony': PretendPedalKind('Harmonizer', [
    PretendControl(4, 'Lead level', 0.794, -60, 6, 'dB'),
    PretendControl(5, 'Harmony level', 0.708, -60, 6, 'dB'),
    PretendControl(15, 'Voice 1 level', 0.909, -60, 6, 'dB'),
    PretendControl(22, 'Voice 2 level', 0.909, -60, 6, 'dB'),
  ]),
  'tune': PretendPedalKind('Smart tune', [
    PretendControl(0, 'Speed', 0.6, 1, 1000, 'ms'),
    PretendControl.choice(1, 'Scale root', 9 / 11, _keys),
    PretendControl.choice(2, 'Scale', 1 / 3, [
      'Major', 'Minor', 'Dorian', 'Chromatic', //
    ]),
    PretendControl(3, 'Reference', 0.5, 420, 460, 'Hz'),
  ]),
  'wham': PretendPedalKind('Whammy', [PretendControl(0, 'Pedal', 0.4)]),
  'eq': PretendPedalKind('Four-band EQ', [
    PretendControl(1, 'Low', 0.517, -18, 18, 'dB'),
    PretendControl(4, 'Mid', 0.478, -18, 18, 'dB'),
    PretendControl(5, 'Mid frequency', 0.346, 40, 8000, 'Hz'),
    PretendControl(10, 'High', 0.519, -18, 18, 'dB'),
  ]),
  'paraeq': PretendPedalKind('Parametric EQ', [
    PretendControl(0, 'Low cut', 0.278, 20, 8000, 'Hz'),
    PretendControl(7, 'Mid', 0.5, -18, 18, 'dB'),
    PretendControl(8, 'Mid frequency', 0.512, 120, 16000, 'Hz'),
    PretendControl(9, 'Mid Q', 0.215),
    PretendControl(13, 'High cut', 1, 120, 20000, 'Hz'),
  ]),
  'lpf': PretendPedalKind('Low-pass filter', [
    PretendControl(0, 'Cutoff', 0.666, 20, 20000, 'Hz'),
    PretendControl(1, 'Resonance', 0.708),
  ]),
  'wah': PretendPedalKind('Wah', [PretendControl(0, 'Pedal', 0.4)]),
  'vinyl': PretendPedalKind('Vinyl', [
    PretendControl(0, 'Drive', 0.387),
    PretendControl(1, 'Frequency', 0.911, 50, 5000, 'Hz'),
    PretendControl(2, 'Noise', 0.063),
    PretendControl(3, 'Noise tone', 0.045),
  ]),
  'comp': PretendPedalKind('Compressor', [
    PretendControl(0, 'Threshold', 0.292, 0, -60, 'dB'),
    PretendControl.hidden(1, 'Ratio', 0.5),
    PretendControl(2, 'Attack', 0.692, 0.1, 300, 'ms'),
    PretendControl.hidden(3, 'Release', 0.4, 10, 4000, 'ms'),
    PretendControl(4, 'Make-up', 0.053, 0, 30, 'dB'),
  ]),
  'gate': PretendPedalKind('High-pass gate', [
    PretendControl(0, 'High-pass', 0.534, 1, 1000, 'Hz'),
    PretendControl(1, 'Threshold', 0, -120, 0, 'dB'),
  ]),
  'transient': PretendPedalKind('Transient', [
    PretendControl(0, 'Attack', 0.75),
    PretendControl(1, 'Attack length', 0.48),
    PretendControl(2, 'Sustain', 0.6),
  ]),
  'volume': PretendPedalKind('Volume', [
    PretendControl(0, 'Volume', 0.5, -12, 12, 'dB'),
  ]),
};

/// The key in [kPretendPedals] of the pedal drawn as [look], or null.
String? pretendKindOf(String look) => kPretendPedals.keys
    .where((kind) => kPretendPedals[kind]!.look == look)
    .firstOrNull;

/// The groups of the shelf and the keys of their pedals.
const Map<String, List<String>> kPretendGroups = {
  'Drive': ['overdrive', 'dist', 'amp', 'degrade'],
  'Reverb': ['reverb', 'spring', 'ambience', 'dubverb'],
  'Delay': ['delay', 'dub', 'echo'],
  'Movement': ['chorus', 'mod', 'tremolo', 'pumper', 'slicer', 'doubler'],
  'Pitch': ['octaves', 'pitch', 'harmony', 'tune', 'wham'],
  'Tone': ['eq', 'paraeq', 'lpf', 'wah', 'vinyl'],
  'Control': ['comp', 'gate', 'transient', 'volume'],
};

/// [english] as the console writes it in [language].
String pretendText(String english, String language) =>
    (language == 'es' ? _spanish[english] : null) ?? english;

// The console's own words. What is not here is the same in both languages.
const Map<String, String> _spanish = {
  'Ambience': 'Ambiente',
  'Amp': 'Amplificador',
  'Attack': 'Ataque',
  'Attack length': 'Duración del ataque',
  'Bass': 'Graves',
  'Cabinet': 'Gabinete',
  'Chromatic': 'Cromática',
  'Compressor': 'Compresor',
  'Cutoff': 'Corte',
  'Damping': 'Amortiguación',
  'Decay': 'Caída',
  'Degrade': 'Degradación',
  'Density': 'Densidad',
  'Depth': 'Profundidad',
  'Distortion': 'Distorsión',
  'Dorian': 'Dórica',
  'Doubler': 'Doblador',
  'Dub delay': 'Delay dub',
  'Dub reverb': 'Reverb dub',
  'Echo': 'Eco',
  'Feedback': 'Retroalimentación',
  'Filter': 'Filtro',
  'Four-band EQ': 'EQ de 4 bandas',
  'Frequency': 'Frecuencia',
  'Harmonizer': 'Armonizador',
  'Harmony level': 'Armonías',
  'High': 'Agudos',
  'High cut': 'Corte de agudos',
  'High mode': 'Modo alto',
  'High-pass': 'Pasaaltos',
  'High-pass gate': 'Pasaaltos y puerta',
  'L/R ratio': 'Relación I/D',
  'Lead level': 'Voz principal',
  'Length': 'Duración',
  'Level': 'Nivel',
  'Lo/Hi': 'Graves/agudos',
  'Low': 'Graves',
  'Low cut': 'Corte de graves',
  'Low-pass filter': 'Filtro pasabajos',
  'Major': 'Mayor',
  'Make-up': 'Compensación',
  'Mid': 'Medios',
  'Mid Q': 'Q medios',
  'Mid frequency': 'Frecuencia de medios',
  'Minor': 'Menor',
  'Mix': 'Mezcla',
  'Mode': 'Modo',
  'Modern': 'Moderno',
  'Modulation': 'Modulación',
  'Movement': 'Movimiento',
  'Noise': 'Ruido',
  'Noise tone': 'Tono del ruido',
  'Octave 1': 'Octava 1',
  'Octave 2': 'Octava 2',
  'Off': 'Apagado',
  'On': 'Encendido',
  'Input': 'Entrada',
  'Outputs': 'Salidas',
  'Parametric EQ': 'EQ paramétrico',
  'Pattern': 'Patrón',
  'Pitch': 'Tono',
  'Pitch shift': 'Cambio de tono',
  'Rate': 'Velocidad',
  'Ratio': 'Relación',
  'Reference': 'Referencia',
  'Release': 'Liberación',
  'Resonance': 'Resonancia',
  'Room': 'Sala',
  'Scale': 'Escala',
  'Scale root': 'Tónica',
  'Separation': 'Separación',
  'Shift': 'Desplazamiento',
  'Speed': 'Velocidad',
  'Spring reverb': 'Reverb de resorte',
  'Step': 'Paso',
  'Sustain': 'Sostenido',
  'Tail': 'Cola',
  'Threshold': 'Umbral',
  'Time': 'Tiempo',
  'Tone': 'Tono',
  'Transient': 'Transitorios',
  'Treble': 'Agudos',
  'Tremolo': 'Trémolo',
  'Vinyl': 'Vinilo',
  'Voice 1 level': 'Voz 1',
  'Voice 2 level': 'Voz 2',
  'Volume': 'Volumen',
  'Vocal': 'Voz',
  'Vocal tuner': 'Afinador de voz',
  'Guitar': 'Guitarra',
  'Studio': 'Estudio',
  'Drums': 'Batería',
  'Rhythm': 'Ritmo',
};
