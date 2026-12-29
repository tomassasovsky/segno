import 'package:looper_repository/looper_repository.dart';
import 'package:segno/l10n/l10n.dart';

/// What each [RecordTiming] is called on the Loop settings pages. One table
/// for the choice buttons and the notes.
Map<RecordTiming, String> recordTimingLabels(AppLocalizations l10n) => {
  RecordTiming.immediately: l10n.loopTimingImmediately,
  RecordTiming.loopStart: l10n.loopTimingLoopStart,
  RecordTiming.bar: l10n.loopTimingBar,
  RecordTiming.half: l10n.loopTimingHalf,
  RecordTiming.quarter: l10n.loopTimingQuarter,
  RecordTiming.eighth: l10n.loopTimingEighth,
  RecordTiming.sixteenth: l10n.loopTimingSixteenth,
};

/// What each Quantize note value is called.
String loopQuantizeNoteLabel(AppLocalizations l10n, LoopQuantizeNote note) =>
    switch (note) {
      LoopQuantizeNote.off => l10n.loopQuantizeOff,
      LoopQuantizeNote.quarter => l10n.loopQuantizeQuarter,
      LoopQuantizeNote.eighth => l10n.loopQuantizeEighth,
      LoopQuantizeNote.eighthTriplet => l10n.loopQuantizeEighthTriplet,
      LoopQuantizeNote.sixteenth => l10n.loopQuantizeSixteenth,
      LoopQuantizeNote.sixteenthTriplet => l10n.loopQuantizeSixteenthTriplet,
    };

/// A length preset as the editor names it: Auto, or the bars.
String lengthPresetLabel(AppLocalizations l10n, int bars) =>
    bars <= 0 ? l10n.loopLengthAuto : l10n.lengthPresetBars(bars);

/// The decay readout: Off, or the percent.
String overdubDecayReadout(AppLocalizations l10n, int percent) =>
    percent <= 0 ? l10n.loopDecayOff : l10n.loopDecayPercent(percent);

/// A time signature as the pages write it.
String timeSignatureLabel(int num, int den) => '$num/$den';
