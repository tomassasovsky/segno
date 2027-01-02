import 'package:audio_values/audio_values.dart';
import 'package:companion_protocol/src/wire.dart';

/// Reads a [LoopQuantize].
LoopQuantize quantizeFromJson(Map<String, Object?> json) => LoopQuantize(
  json.readEnum('note', LoopQuantizeNote.values),
  amount: json.read('amount'),
);

/// Writes [quantize].
Map<String, Object?> quantizeToJson(LoopQuantize quantize) => {
  'note': quantize.note.name,
  'amount': quantize.amount,
};
