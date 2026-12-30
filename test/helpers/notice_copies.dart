import 'package:backing_repository/backing_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/control/model/foot_length.dart';
import 'package:segno/control/model/foot_peel.dart';
import 'package:segno/control/model/foot_quantize.dart';
import 'package:segno/control/model/foot_tempo.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/control/model/foot_tuner.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/foot_backing_view.dart';
import 'package:segno/looper/view/foot_bounce_view.dart';
import 'package:segno/looper/view/foot_length_view.dart';
import 'package:segno/looper/view/foot_peel_view.dart';
import 'package:segno/looper/view/foot_quantize_view.dart';
import 'package:segno/looper/view/foot_tempo_view.dart';
import 'package:segno/looper/view/foot_transpose_view.dart';
import 'package:segno/looper/view/looper_mode_change.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/tuner/view/foot_tuner_view.dart';

/// One message as the top bar draws it.
typedef NoticeCopy = ({
  String name,
  NoticeTone tone,
  NoticeText title,
  NoticeText? body,
  NoticeText? shortBody,
  NoticeText? action,
  NoticeText? secondary,
});

NoticeCopy _copy(
  String name,
  NoticeText title, {
  NoticeTone tone = NoticeTone.warning,
  NoticeText? body,
  NoticeText? shortBody,
  NoticeText? action,
  NoticeText? secondary,
}) => (
  name: name,
  tone: tone,
  title: title,
  body: body,
  shortBody: shortBody,
  action: action,
  secondary: secondary,
);

/// Every message the console says in its top bar (#1562), with the longest
/// values its placeholders take on the console.
final noticeCopies = <NoticeCopy>[
  // Must-act.
  _copy(
    'device lost',
    (l) => l.deviceLostNamedBanner('Scarlett 18i20'),
    tone: NoticeTone.critical,
    action: (l) => l.deviceLostBannerAction,
  ),
  _copy(
    'waiting for the device',
    (l) => l.audioRecoveryWaitingBanner,
    tone: NoticeTone.critical,
    body: (l) => l.audioRecoveryWaitingBody,
    action: (l) => l.deviceLostBannerAction,
  ),
  _copy(
    'waiting for the named device',
    (l) => l.audioRecoveryWaitingNamedBanner('Scarlett 18i20'),
    tone: NoticeTone.critical,
    body: (l) => l.audioRecoveryWaitingBody,
    action: (l) => l.deviceLostBannerAction,
  ),
  _copy(
    'loops cleared',
    (l) => l.deviceRestoredClearedTitle,
    tone: NoticeTone.critical,
    body: (l) => l.deviceRestoredClearedBanner(44100, 48000),
    action: (l) => l.stageLibrary,
  ),
  _copy(
    'engine stopped',
    (l) => l.engineStoppedBanner,
    tone: NoticeTone.critical,
    action: (l) => l.deviceLostBannerAction,
  ),
  _copy(
    'shared USB port',
    (l) => l.sharedPortTitle('Scarlett 18i20 USB'),
    body: (l) => l.sharedPortBody,
    secondary: (l) => l.dismiss,
  ),
  _copy('audio starting', (l) => l.audioStartingBanner),
  _copy(
    'effects held',
    (l) => l.fxHeldTitle,
    body: (l) => l.fxHeldTake('TRACK 8', 'Acoustic guitar'),
    shortBody: (l) => 'TRACK 8',
    action: (l) => l.fxHeldOpen,
    secondary: (l) => l.dismiss,
  ),
  _copy(
    'missing ports',
    (l) => l.missingOutputs(23, 24),
    action: (l) => l.missingPortsOpen,
    secondary: (l) => l.dismiss,
  ),
  _copy(
    'session boot',
    (l) => l.sessionBootRecoveryTitle,
    tone: NoticeTone.critical,
    body: (l) => l.sessionBootRecoveryBody,
    action: (l) => l.powerRetry,
  ),
  _copy(
    'monitor',
    (l) => l.monitorRestoreFailedTitle,
    action: (l) => l.powerRetry,
  ),
  _copy(
    'mix',
    (l) => l.mixSettingsRecoveryTitle,
    tone: NoticeTone.critical,
    body: (l) => l.mixSettingsStoppedBody,
    action: (l) => l.powerRetry,
  ),
  for (final title in <NoticeText>[
    (l) => l.clickSettingsRecoveryTitle,
    (l) => l.clickModeSettingsRecoveryTitle,
    (l) => l.recordStartSettingsRecoveryTitle,
    (l) => l.decaySettingsRecoveryTitle,
    (l) => l.oneShotSettingsRecoveryTitle,
    (l) => l.recordLengthSettingsRecoveryTitle,
    (l) => l.recordTimingSettingsRecoveryTitle,
    (l) => l.fadeSettingsRecoveryTitle,
    (l) => l.backingMixSettingsRecoveryTitle,
    (l) => l.clickPanSettingsRecoveryTitle,
    (l) => l.followTempoSettingsRecoveryTitle,
    (l) => l.pitchModeSettingsRecoveryTitle,
    (l) => l.loopQuantizeSettingsRecoveryTitle,
    (l) => l.instrumentsSettingsRecoveryTitle,
  ])
    _copy('settings recovery', title, action: (l) => l.powerRetry),
  _copy(
    'power cycle',
    (l) => l.powerCycleBannerTitle,
    action: (l) => l.powerCycleBannerDismiss,
  ),
  // Passing.
  for (final title in <NoticeText>[
    (l) => l.clickSettingsRefusedTitle,
    (l) => l.clickModeSettingsRefusedTitle,
    (l) => l.recordStartSettingsRefusedTitle,
    (l) => l.decaySettingsRefusedTitle,
    (l) => l.oneShotSettingsRefusedTitle,
    (l) => l.recordLengthSettingsRefusedTitle,
    (l) => l.recordTimingSettingsRefusedTitle,
    (l) => l.fadeSettingsRefusedTitle,
    (l) => l.backingMixSettingsRefusedTitle,
    (l) => l.clickPanSettingsRefusedTitle,
    (l) => l.followTempoSettingsRefusedTitle,
    (l) => l.pitchModeSettingsRefusedTitle,
    (l) => l.loopQuantizeSettingsRefusedTitle,
    (l) => l.instrumentsSettingsRefusedTitle,
    (l) => l.mixSettingsNotSaved,
    (l) => l.mixSettingsNotApplied,
  ])
    _copy('settings refused', title),
  _copy(
    'bluetooth',
    (l) => l.bluetoothRetiredTitle,
    tone: NoticeTone.neutral,
    body: (l) => l.bluetoothRetiredNotice(2),
  ),
  _copy(
    'recovery wait',
    (l) => l.recoveryWaitTitle,
    body: (l) => l.recoveryWaitBody,
  ),
  _copy(
    'recovery bounce failed',
    (l) => l.recoveryBounceFailedRedoTitle,
    body: (l) => l.recoveryBounceFailedBody,
  ),
  _copy(
    'recovery bounce',
    (l) => l.recoveryBounceTitle,
    body: (l) => l.recoveryBounceRedoBody,
  ),
  _copy(
    'recovery mode',
    (l) => l.recoveryModeTitle,
    body: (l) => l.recoveryModeRedoBody,
  ),
  _copy(
    'device back',
    (l) => l.deviceReconnectedSnackbar('Scarlett 18i20'),
    tone: NoticeTone.success,
  ),
  _copy(
    'device back, a track dropped',
    (l) => l.deviceReconnectedSnackbar('Scarlett 4i4'),
    body: (l) => l.deviceRestoredPartialToastBody(2, '3, 7'),
  ),
  _copy(
    'MIDI clock not saved',
    (l) => l.midiSyncSaveFailedTitle,
    body: (l) => l.midiSyncSaveFailedBody,
  ),
  _copy(
    'MIDI clock unreadable',
    (l) => l.midiSyncUnreadableTitle,
    body: (l) => l.midiSyncUnreadableBody,
  ),
  for (final (name, body) in <(String, String Function(AppLocalizations))>[
    ('ended', (l) => l.midiClockLostEnded),
    ('cancelled', (l) => l.midiClockLostCancelled),
    ('not played', (l) => l.midiClockLostNotPlayed),
    ('playing', (l) => l.midiClockLostPlaying),
    ('stopped', (l) => l.midiClockLostStopped),
  ])
    _copy('MIDI clock lost, $name', (l) => l.midiClockLostTitle, body: body),
  _copy(
    'tempo source locked',
    (l) => l.midiSyncSourceKeptTitle,
    body: (l) => l.midiSyncSourceLockedBody,
  ),
  _copy(
    'tempo source refused',
    (l) => l.midiSyncSourceKeptTitle,
    body: (l) => l.midiSyncSourceRefusedBody,
  ),
  _copy(
    'session tempo skipped',
    (l) => l.midiSyncSessionTempoTitle,
    body: (l) => l.midiSyncSessionTempoBody('119.9'),
  ),
  _copy(
    'track off the MIDI clock',
    (l) => l.midiClockDetachedTitle,
    body: (l) => l.midiClockDetachedBody,
  ),
  _copy(
    'midi lost',
    (l) => l.midiLostToastTitle,
    body: (l) => l.midiLostToastBody,
  ),
  _copy(
    'midi back',
    (l) => l.midiReconnectedSnackbar('nanoKONTROL2'),
    tone: NoticeTone.success,
  ),
  _copy(
    'weak charger',
    (l) => l.weakChargerToast('45'),
    body: (l) => l.weakChargerBody,
  ),
  _copy(
    'low power',
    (l) => l.lowPowerTitle,
    body: (l) => l.lowPowerBody,
    secondary: (l) => l.dismiss,
  ),
  _copy(
    'update',
    (l) => l.updateBannerTitle('1.62.0'),
    tone: NoticeTone.neutral,
    action: (l) => l.updateBannerUpdateAction,
  ),
  _copy(
    'update ready',
    (l) => l.updateReadyTitle('1.62.0'),
    tone: NoticeTone.neutral,
    action: (l) => l.updateReadyOpen,
    secondary: (l) => l.updatesPageDismiss,
  ),
  _copy(
    'usb update failed',
    (l) => l.usbUpdateFailedTitle,
    action: (l) => l.setupInstallFromUsb,
  ),
  _copy('waveform window', (l) => l.waveformWindowFailedBanner),
  _copy(
    'fx stop changed',
    (l) => l.footFxStopChanged,
    tone: NoticeTone.neutral,
    body: (l) => l.footFxModeChanged,
  ),
  _copy(
    'save to fell back',
    (l) => l.saveToFellBack('SanDisk Ultra'),
    body: (l) => l.saveToFellBackBody,
  ),
  _copy(
    'boot mode',
    (l) => l.bootModeRetiredNotice,
    tone: NoticeTone.neutral,
    body: (l) => l.bootModeRetiredBody,
  ),
  _copy(
    'undo clear all',
    (l) => l.undoClearAllToast,
    tone: NoticeTone.neutral,
    action: (l) => l.undoClearAllAction,
  ),
  _copy('foot mixer', (l) => l.footMixerFailure),
  _copy('fade empty', (l) => l.footFadeRefusedEmpty(2)),
  _copy('fade failure', (l) => l.footFadeFailure),
  _copy('fx unavailable', (l) => l.footFxUnavailable),
  _copy('fx failure', (l) => l.footFxFailure),
  _copy('reverse empty', (l) => l.footReverseRefusedEmpty(2)),
  _copy('reverse failure', (l) => l.footReverseFailure),
  for (final refusal in FootTransposeRefusal.values)
    _copy(
      'transpose ${refusal.name}',
      (l) => footTransposeRefusalText(l, refusal),
    ),
  for (final refusal in FootQuantizeRefusal.values)
    _copy(
      'quantize ${refusal.name}',
      (l) => footQuantizeRefusalText(l, refusal),
    ),
  _copy('transposed overdub', (l) => l.transposeRecordRefused),
  for (final refusal in FootTempoRefusal.values)
    for (final clearing in [false, true])
      _copy(
        'tempo ${refusal.name}${clearing ? ' clear' : ''}',
        footTempoRefusalText(refusal, clearing: clearing).title,
        body: footTempoRefusalText(refusal, clearing: clearing).body,
      ),
  for (final refusal in FootPeelRefusal.values)
    _copy('peel ${refusal.name}', (l) => footPeelRefusalText(l, refusal)),
  for (final refusal in FootTunerRefusal.values)
    _copy('tuner ${refusal.name}', (l) => footTunerRefusalText(l, refusal)),
  for (final refusal in FootLengthRefusal.values)
    _copy('length ${refusal.name}', (l) => footLengthRefusalText(l, refusal)),
  _copy('action unknown', (l) => l.assignedActionUnknownRefused),
  _copy(
    'action refused',
    (l) => l.assignedActionRefused('Selected track · Overdub'),
  ),
  _copy('session saved', (l) => l.sessionSaved, tone: NoticeTone.success),
  _copy(
    'session saved without the Bounce Undo',
    (l) => l.sessionSavedAs('Night set, second half'),
    body: (l) => l.sessionSavedBounceNotKept,
    tone: NoticeTone.success,
  ),
  for (final reason in BackingFailureReason.values)
    _copy(
      'backing ${reason.name}',
      (l) => footBackingFailureText(
        l,
        BackingFailure(reason, name: 'Evening lights.wav'),
      ),
    ),
  for (final notice in FootBounceNotice.values)
    if (notice != FootBounceNotice.landed)
      _copy('bounce ${notice.name}', (l) => footBounceNoticeText(l, notice)),
  _copy(
    'session saved as',
    (l) => l.sessionSavedAs('Night set, second half'),
    tone: NoticeTone.success,
  ),
  _copy(
    'session opened',
    (l) => l.sessionOpened('Night set, second half'),
    tone: NoticeTone.success,
  ),
  _copy(
    'session converted',
    (l) => l.sessionLoadedConverted,
    tone: NoticeTone.success,
    body: (l) => l.sessionConvertedKept,
  ),
  _copy(
    'session converted for now',
    (l) => l.sessionLoadedConvertedUnsaved,
    tone: NoticeTone.success,
    body: (l) => l.sessionConvertedNotWritten,
  ),
  _copy(
    'session sample rate',
    (l) => l.sessionLoadFailed,
    body: (l) => l.sessionLoadSampleRate,
    action: (l) => l.deviceLostBannerAction,
  ),
  _copy(
    'session newer',
    (l) => l.sessionLoadFailed,
    body: (l) => l.sessionLoadNewer,
  ),
  _copy(
    'session unconvertible',
    (l) => l.sessionLoadFailed,
    body: (l) => l.sessionLoadUnconvertible,
  ),
  _copy(
    'session audio damaged',
    (l) => l.sessionLoadFailed,
    body: (l) => l.sessionLoadAudioDamaged,
  ),
  _copy(
    'session mode mismatch',
    (l) => l.sessionLoadFailed,
    body: (l) => l.sessionLoadModeMismatch,
  ),
  for (final kind in GuardKind.values)
    _copy('busy ${kind.name}', (l) => l.operationBusy(kind.name)),
  _copy('save failed', (l) => l.librarySaveFailed),
  _copy(
    'save failed, Internal nearly full',
    (l) => l.sessionSaveFailedLowSpace,
  ),
  _copy('open session protected', (l) => l.libraryDeleteCurrentRefused),
  _copy('folder not empty', (l) => l.libraryFolderNotEmpty),
  _copy('take running', (l) => l.libraryTakeStillRunning),
  _copy('template', (l) => l.sessionTemplateDoesNotFit),
  _copy(
    'new session not saved',
    (l) => l.sessionNewLoopNotSaved('New session 12'),
  ),
  _copy('track names', (l) => l.sessionTrackNamesNotSaved),
  _copy('low disk', (l) => l.perfLowDiskBlocked),
  _copy('interface switch refused', (l) => l.routingInterfaceRefused),
  _copy('drive unavailable', (l) => l.perfArmDriveUnavailable),
  for (final kind in GuardKind.values)
    _copy(
      'arm refused ${kind.name}',
      (l) => l.perfArmRefused,
      body: (l) => l.operationBusy(kind.name),
    ),
  _copy(
    'not recovered',
    (l) => l.perfTakesNotRecovered(3),
    body: (l) => l.perfTakesNotRecoveredBody(3),
    action: (l) => l.consoleTryAgain,
  ),
  _copy(
    'recovering',
    (l) => l.perfTakesRecovering(3),
    tone: NoticeTone.neutral,
  ),
  _copy('recovered', (l) => l.perfTakesRecovered(3), tone: NoticeTone.success),
  _copy('discarded', (l) => l.perfDiscarded, tone: NoticeTone.neutral),
  _copy(
    'stopped idle',
    (l) => l.perfStoppedIdle(20),
    body: (l) => l.perfStoppedKept,
  ),
  _copy(
    'stopped at the longest length',
    (l) => l.perfStoppedLengthLimit,
    body: (l) => l.perfStoppedKept,
  ),
  // The longest mode name in each language is measured with every reason.
  for (final gate in LooperModeGate.values)
    for (final mode in LooperMode.values)
      _copy(
        'mode ${mode.name} ${gate.name}',
        (l) => looperModeRefusal(l, mode, gate),
      ),
  _copy(
    'loop settings',
    (l) => l.loopSettingsRefused,
    body: (l) => l.loopSettingsRefusedBody,
  ),
  _copy('fx refused', (l) => l.fxChangeNotApplied),
  _copy('fx no room to add', (l) => l.fxNoRoomToAdd),
  _copy('fx no room to turn on', (l) => l.fxNoRoomToTurnOn),
  _copy('fx no room for a setting', (l) => l.fxNoRoomForSetting),
  _copy('storage', (l) => l.storageActionFailed),
  _copy(
    'preset saved',
    (l) => l.fxPresetSaved('Clean shimmer'),
    tone: NoticeTone.success,
  ),
  _copy('display not saved', (l) => l.displayBrightnessSaveFailed),
  _copy(
    'interface plugged in',
    (l) => l.audioPluggedTitle('Scarlett 18i20'),
    tone: NoticeTone.neutral,
    action: (l) => l.audioPluggedUse,
  ),
  _copy(
    'pedal plugged in',
    (l) => l.pedalPluggedTitle('CTRL 2'),
    tone: NoticeTone.neutral,
    action: (l) => l.pedalPluggedSetUp,
  ),
  _copy(
    'backup',
    (l) => l.backupBandTitle('Night set, second half'),
    tone: NoticeTone.neutral,
    body: (l) => l.backupBandShare(100),
  ),
  _copy(
    'auto loop detection',
    (l) => l.autoLoopDetectedTitle,
    tone: NoticeTone.neutral,
    body: (l) => l.autoLoopDetectedBody,
  ),
  _copy(
    'record refused',
    (l) => l.recordRefusedTitle,
    body: (l) => l.recordRefusedBody,
  ),
  _copy(
    'record with the memory full',
    (l) => l.recordRefusedTitle,
    body: (l) => l.recordMemoryFullBody,
  ),
  _copy(
    'damaged signal on two outputs',
    (l) => l.outputFaultTitle(l.outputTwoPairsLabel(1, 2, 3, 4)),
    action: (l) => l.stageMenuSound,
  ),
];
