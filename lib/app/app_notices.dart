import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:midi_device_repository/midi_device_repository.dart'
    show MidiConnection;
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/notices/notices.dart';

/// The ids of the app's notices (#1562): one per cause, so a cause shows one
/// notice and a widget test can ask the notice centre for it.
///
/// A lost audio interface is a standing condition (the engine stops, nothing
/// is heard), so its id is raised and cleared; a lost MIDI controller leaves
/// the loops playing, so it passes by. Both returns are passing
/// confirmations.
abstract final class AppNoticeId {
  static const clickModeSettings = 'clickModeSettings';
  static const recordStartSettings = 'recordStartSettings';
  static const recordingInputRequired = 'recordingInputRequired';
  static const recordRefused = 'recordRefused';
  static const memoryFull = 'memoryFull';
  static const overdubRefused = 'overdubRefused';
  static const speedRecordRefused = 'speedRecordRefused';
  static const transposeRecordRefused = 'transposeRecordRefused';
  static const deviceLost = 'deviceLost';
  static const deviceMaterialCleared = 'deviceMaterialCleared';
  static const engineStopped = 'engineStopped';
  static const audioStarting = 'audioStarting';
  static const fxHeld = 'fxHeld';
  static const fxHeldOpen = 'fxHeld_open';
  static const fxHeldDismiss = 'fxHeld_dismiss';
  static const missingPorts = 'missingPorts';
  static const missingPortsOpen = 'missingPorts_open';
  static const missingPortsDismiss = 'missingPorts_dismiss';
  static const sharedPort = 'sharedPort';
  static const sharedPortDismiss = 'sharedPort_dismiss';
  static const deviceRestored = 'deviceRestored';
  static const deviceRestoredPartial = 'deviceRestoredPartial';
  static const midiLost = 'midiLost';
  static const midiRestored = 'midiRestored';
  static const midiSyncSettings = 'midiSyncSettings';
  static const midiSyncSource = 'midiSyncSource';
  static const midiSyncSessionTempo = 'midiSyncSessionTempo';
  static const midiClockLost = 'midiClockLost';
  static const midiClockDetached = 'midiClockDetached';
  static const sessionBootRecovery = 'sessionBootRecovery';
  static const monitorRestore = 'monitorRestore';
  static const powerCycle = 'powerCycle';
  static const powerCycleDismiss = 'powerCycle_dismiss';
  static const weakCharger = 'weakCharger';
  static const lowPower = 'lowPower';
  static const lowPowerDismiss = 'lowPower_dismiss';
  static const update = 'update';
  static const updateAction = 'update_update';
  static const updateNotNow = 'update_notNow';
  static const updateReady = 'updateReady';
  static const updateReadyOpen = 'updateReady_open';
  static const updateReadyDismiss = 'updateReady_dismiss';

  /// A USB update failed away from its page.
  static const usbUpdateFailed = 'usbUpdateFailed';

  /// Opens Install from USB from [usbUpdateFailed].
  static const usbUpdateFailedOpen = 'usbUpdateFailed_open';
  static const waveformFailed = 'waveformWindowFailed';
  static const bootModeRetired = 'bootModeRetired';
  static const fxStopChanged = 'fxStopChanged';
  static const fxTakePrinted = 'fxTakePrinted';
  static const fxBindOverBudget = 'fxBindOverBudget';
  static const saveToFellBack = 'saveToFellBack';
  static const bluetoothRetired = 'bluetoothRetired';
  static const outputFault = 'outputFault';
  static const recoveryRefused = 'recoveryRefused';
  static const undoClearAll = 'undoClearAll';
  static const undoClearAllAction = 'undoClearAll_undo';
  static const footMixerFailure = 'footMixerFailure';
  static const footFadeFailure = 'footFadeFailure';
  static const footReverseFailure = 'footReverseFailure';
  static const footSpeedFailure = 'footSpeedFailure';
  static const footTransposeRefused = 'footTransposeRefused';
  static const footQuantizeRefused = 'footQuantizeRefused';
  static const tempoRefused = 'tempoRefused';
  static const footBounce = 'footBounce';
  static const useInLoop = 'useInLoop';
  static const footBackingFailed = 'footBackingFailed';
  static const footPeelRefused = 'footPeelRefused';
  static const assignedActionRefused = 'assignedActionRefused';
  static const externalControl = 'externalControl';

  /// An external control had the keyboard play another instrument. The stage
  /// leaves it out: its band names the instrument.
  static const externalInstrument = 'externalInstrument';
  static const footTunerRefused = 'footTunerRefused';
  static const interfaceSwitchRefused = 'interfaceSwitchRefused';
  static const footFxFailure = 'footFxFailure';
  static const footLengthRefused = 'footLengthRefused';
  static const lengthHistoryRefused = 'lengthHistoryRefused';
  static const autoLoopDetected = 'autoLoopDetected';
  static const mixSettings = 'mixSettings';
  static const retry = 'retry';
  static const clickSettings = 'clickSettings';
  static const decaySettings = 'decaySettings';
  static const oneShotSettings = 'oneShotSettings';
  static const followTempoSettings = 'followTempoSettings';
  static const pitchModeSettings = 'pitchModeSettings';
  static const loopQuantizeSettings = 'loopQuantizeSettings';
  static const recordLengthSettings = 'recordLengthSettings';
  static const recordTimingSettings = 'recordTimingSettings';
  static const fadeSettings = 'fadeSettings';
  static const backingMixSettings = 'backingMixSettings';
  static const clickPanSettings = 'clickPanSettings';
  static const instrumentsSettings = 'instrumentsSettings';
  static const instruments = 'instruments';
  static const session = 'session';
  static const sessionKeptApart = 'sessionKeptApart';
  static const sessionAudioDropped = 'sessionAudioDropped';
  static const sessionAudioDroppedUndo = 'sessionAudioDropped_undo';
  static const performance = 'performance';
  static const looperMode = 'looperMode';
  static const loopSettings = 'loopSettings';
  static const tempoClearRefused = 'tempoClearRefused';
  static const fx = 'fx';
  static const fxPreset = 'fxPreset';
  static const fxCatalogue = 'fxCatalogue';
  static const fxCatalogueRetry = 'fxCatalogue_retry';
  static const brightnessSave = 'brightnessSave';
  static const idleDimSave = 'idleDimSave';
  static const consoleLedsSave = 'consoleLedsSave';
  static const backup = 'backup';
  static const restoreFailed = 'restoreFailed';
  static const audioPlugged = 'audioPlugged';
  static const audioPluggedUse = 'audioPlugged_use';
  static const pedalPlugged = 'pedalPlugged';
  static const pedalPluggedSetUp = 'pedalPlugged_setUp';
}

/// Retry on the must-act recovery [id]: [retry] runs it, and the owner ends
/// the message when it reports the recovery over.
NoticeAction retryAction(String id, void Function() retry) => NoticeAction(
  id: '${id}_${AppNoticeId.retry}',
  label: (l10n) => l10n.powerRetry,
  onPressed: retry,
);

/// Retry on a must-act recovery: runs [recover] and ends the message [id]
/// in [notices] when it says the condition is over. [recover] reads the
/// owner's state after its attempt, so a failure raised while it ran keeps
/// the message, and a success after it clears it.
NoticeAction retryNoticeAction(
  NoticesCubit notices,
  String id,
  Future<bool> Function() recover,
) => retryAction(
  id,
  () => unawaited(
    recover().then((recovered) {
      if (recovered && !notices.isClosed) notices.clear(id);
    }),
  ),
);

/// Auto loop detection trimmed a track's first loop (SEG-226, the
/// NoticeDetect boards). It offers Undo only when that returns the take as
/// pressed.
Notice autoLoopDetectedNotice({required bool undoKeepsPress}) => Notice(
  id: AppNoticeId.autoLoopDetected,
  icon: undoKeepsPress ? NoticeIcon.undo : null,
  overline: (l10n) => l10n.autoLoopDetectedOverline,
  title: (l10n) => l10n.autoLoopDetectedTitle,
  body: undoKeepsPress ? (l10n) => l10n.autoLoopDetectedBody : null,
);

/// The Pi measures too little voltage from its supply (SEG-102): what to do,
/// and a cross that runs [onDismiss].
Notice lowPowerNotice({required void Function() onDismiss}) => Notice(
  id: AppNoticeId.lowPower,
  tone: NoticeTone.warning,
  icon: NoticeIcon.plugZap,
  title: (l10n) => l10n.lowPowerTitle,
  body: (l10n) => l10n.lowPowerBody,
  secondary: NoticeAction(
    id: AppNoticeId.lowPowerDismiss,
    label: (l10n) => l10n.dismiss,
    closes: true,
    onPressed: onDismiss,
  ),
);

/// A write that threw: nothing on the disk changed, so it is a warning
/// that goes by itself.
void showStorageFailed(BuildContext context, String id) =>
    context.read<NoticesCubit>().show(
      Notice(
        id: id,
        tone: NoticeTone.warning,
        title: (l10n) => l10n.storageActionFailed,
      ),
    );

/// The factory effects could not be read, so what a tap asked for did not
/// open. [retry] asks for it again.
Notice fxCatalogueFailedNotice(void Function() retry) => Notice(
  id: AppNoticeId.fxCatalogue,
  tone: NoticeTone.warning,
  title: (l10n) => l10n.fxCatalogueFailed,
  action: NoticeAction(
    id: AppNoticeId.fxCatalogueRetry,
    label: (l10n) => l10n.consoleTryAgain,
    onPressed: retry,
  ),
);

/// Whether a MIDI device's loss or return ([connection]) is the audio
/// interface's own (#860): its own ports go and come back with it, so the
/// interface's message says it once.
///
/// The MIDI device carries the interface's name ("Scarlett 4i4 USB MIDI 1"
/// under "Scarlett 4i4 USB"), and the interface is gone ([audio]) or went
/// or came back moments ago ([audioJustChanged]). Another controller is its
/// own cause whatever the timing, and so is any device while the
/// interface's name is unknown. Only a MIDI device with no name at all is
/// judged by the timing alone.
bool midiIsInterfacesOwn(
  MidiConnection connection,
  AudioSetupState audio, {
  required bool audioJustChanged,
}) {
  // The card's name: a host may add the device's function after a comma.
  final interface = audio.connectivityDeviceName.split(',').first.trim();
  final names = [
    connection.connectivityDeviceName,
    connection.connectivityDeviceId,
  ].where((name) => name.isNotEmpty);
  if (names.isEmpty) return audioJustChanged;
  if (interface.isEmpty) return false;
  if (!names.any((name) => name.startsWith(interface))) return false;
  final gone = switch (audio.deviceConnectivity) {
    DeviceConnectivity.lost || DeviceConnectivity.waiting => true,
    _ => false,
  };
  return gone || audioJustChanged;
}
