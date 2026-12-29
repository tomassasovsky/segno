import 'package:controller_repository/controller_repository.dart';
import 'package:segno/common/note_name.dart';
import 'package:segno/l10n/l10n.dart';

/// How a MIDI control is named where several sources share one line (an
/// effect's assignments, an instrument's controls).
///
/// Numbers are the ones a controller's manual prints: a CC, Note or Program
/// from 0, a channel from 1.
String midiSourceName(AppLocalizations l10n, MidiSource source) {
  final control = _control(l10n, source);
  final channel = source.channel;
  return channel == null
      ? l10n.midiSourceOnOmni(control)
      : l10n.midiSourceOnChannel(control, channel + 1);
}

/// The control alone, without its channel.
String _control(
  AppLocalizations l10n,
  MidiSource source,
) => switch (source.protocol) {
  MidiProtocol.standard => switch (source.kind) {
    ControllerSourceKind.midiCc => l10n.midiSourceCc(source.number),
    ControllerSourceKind.midiNote => l10n.midiSourceNote(source.number),
    ControllerSourceKind.midiProgram => l10n.midiSourceProgram(source.number),
    ControllerSourceKind.consoleSwitch ||
    ControllerSourceKind.consoleExpression => throw StateError(
      'Console CTRL is not a MIDI source',
    ),
  },
  MidiProtocol.cc14 => l10n.midiSourceCc14(source.number, source.number + 32),
  MidiProtocol.nrpn => l10n.midiSourceNrpn(source.parameter ?? 0),
  MidiProtocol.bankProgram => l10n.midiSourceBankProgram(
    source.bank ?? 0,
    source.number,
  ),
  MidiProtocol.relative => l10n.midiSourceRelative(source.number),
};

/// How the MIDI page names a control: its rows and its editor say
/// "CC 21, ch 1" and name a note by its pitch ("Note C1"), as the SetupMidi
/// board writes them. Lists that join several sources with commas keep
/// [midiSourceName].
String midiSourceLabel(AppLocalizations l10n, MidiSource source) {
  final control = _pageControl(l10n, source);
  final channel = source.channel;
  return channel == null
      ? l10n.setupMidiSourceOnOmni(control)
      : l10n.setupMidiSourceOnChannel(control, channel + 1);
}

/// The control alone as the MIDI page names it: a note by its pitch.
String _pageControl(AppLocalizations l10n, MidiSource source) =>
    source.protocol == MidiProtocol.standard &&
        source.kind == ControllerSourceKind.midiNote
    ? l10n.setupMidiSourceNote(noteName(source.number))
    : _control(l10n, source);

/// What Learn received: the value out of the largest the format carries, or
/// the step a relative control moved.
String midiReceivedLine(AppLocalizations l10n, MidiControlEvent event) {
  final delta = event.delta;
  if (delta == null) return l10n.midiReceived(event.value, event.maximum);
  return l10n.midiReceivedSteps(delta.abs(), delta > 0 ? '+$delta' : '$delta');
}

/// How the mapping editor names the control it learned: "CC 22, channel 1".
String midiLearnedLabel(AppLocalizations l10n, MidiSource source) {
  final control = _pageControl(l10n, source);
  final channel = source.channel;
  return channel == null
      ? l10n.midiSourceFullOmni(control)
      : l10n.midiSourceFullChannel(control, channel + 1);
}

/// How the mapping editor names a message as it comes in, without its
/// channel: "CC 22", "Note C1", "PC 12".
String midiIncomingLabel(AppLocalizations l10n, MidiSource source) =>
    source.kind == ControllerSourceKind.midiProgram
    ? l10n.midiComingInProgram(source.number)
    : _pageControl(l10n, source);

/// What a message format is called.
String midiFormatLabel(AppLocalizations l10n, MidiProtocol protocol) =>
    switch (protocol) {
      MidiProtocol.standard => l10n.midiFormatStandard,
      MidiProtocol.cc14 => l10n.midiFormatCc14,
      MidiProtocol.nrpn => l10n.midiFormatNrpn,
      MidiProtocol.bankProgram => l10n.midiFormatBankProgram,
      MidiProtocol.relative => l10n.midiFormatRelative,
    };

/// The line under a message format's name, saying what it reads.
String midiFormatDetail(AppLocalizations l10n, MidiProtocol protocol) =>
    switch (protocol) {
      MidiProtocol.standard => l10n.midiFormatStandardDetail,
      MidiProtocol.cc14 => l10n.midiFormatCc14Detail,
      MidiProtocol.nrpn => l10n.midiFormatNrpnDetail,
      MidiProtocol.bankProgram => l10n.midiFormatBankProgramDetail,
      MidiProtocol.relative => l10n.midiFormatRelativeDetail,
    };
