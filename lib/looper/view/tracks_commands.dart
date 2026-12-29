import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:performance_repository/performance_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/binding/track_effects.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/instruments/cubit/computer_keys_cubit.dart';
import 'package:segno/instruments/view/computer_keys_host.dart'
    show computerKeyLabel;
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/shortcuts_help_sheet.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/session/session.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';
import 'package:session_repository/session_repository.dart'
    show SessionConversionChange;

/// The commands for `TracksView`: the keyboard map plus the dispatch+announce
/// helpers that the toolbar buttons and track tiles share, so the pointer and
/// keyboard paths can never drift in what they dispatch or announce. Created
/// per build over the host's [BuildContext] and used synchronously (in
/// [handleKey] and the button/tile callbacks) while mounted.
///
/// The record/mute mode is read from (and toggled on) the shared `PedalCubit`,
/// so `M` here and the pedal's MODE footswitch move the same system state.
class TracksCommands {
  /// Creates commands bound to [context].
  const new(this.context);

  /// The host view's build context (blocs, l10n, and semantics are read here).
  final BuildContext context;

  /// Whether any track is currently playing, overdubbing, or recording — the
  /// predicate the `Space` handler and the Play/Stop All toggle both read.
  bool anyActive(LooperState state) => state.tracks.any(
    (t) =>
        t.state == TrackState.playing ||
        t.state == TrackState.overdubbing ||
        t.state == TrackState.recording,
  );

  /// Whether any track would actually sound on a play-all: it holds a loop and
  /// is not muted. When false, every loaded track is muted (or there is no
  /// loop at all), so starting playback would be silent — the Play All control
  /// is disabled and the `Space` key is a no-op in that case.
  bool anyPlayable(LooperState state) =>
      state.tracks.any((t) => t.hasContent && !t.muted);

  /// Toggles global transport: stops all when [playing], otherwise plays all,
  /// announcing the result.
  void togglePlayAll({required bool playing}) {
    context.read<LooperBloc>().add(
      playing ? const LooperStopAllPressed() : const LooperPlayAllPressed(),
    );
    _announce(
      playing ? context.l10n.a11yStoppedAll : context.l10n.a11yPlayingAll,
    );
  }

  /// Clears every track — the same whole-rig reset the pedal's CLEAR makes
  /// (tracks wiped and re-armed, mode back to record) — and announces it when
  /// it cleared a take. One that waits for the audio is said by its message.
  void clearAll() {
    final control = context.read<ControlCubit>();
    final before = control.state.clearAllPulse;
    control.clearAll();
    if (control.state.clearAllPulse == before) return;
    _announce(context.l10n.a11yAllCleared);
  }

  /// Restores every track a clear-all cleared — the whole-rig counterpart to
  /// [undo] — and announces it. Derived from the live per-track restore points
  /// (`Track.clearRestore`), so it never resurrects a track the engine has
  /// retired. Inert (nothing dispatched, nothing announced) when no track
  /// holds a pending clear, so ⌘⇧C on a rig with nothing to restore is silent.
  void undoClearAll() {
    final pending = context.read<LooperBloc>().state.tracks.any(
      (t) => t.clearRestore,
    );
    if (!pending) return;
    context.read<ControlCubit>().undoClearAll();
    _announce(context.l10n.a11yUndoClearAll);
  }

  /// Undoes the latest overdub pass on [channel] (past the base recording the
  /// track empties, redo-ably) and announces it. Skipped while the track is
  /// actively capturing — the engine rejects it then, and a screen reader must
  /// never hear "Undone" for a no-op. (An undo tapped in the brief
  /// post-punch-out window is queued engine-side and DOES apply, so it
  /// announces normally.) In Peel it brings back the last peeled layer, as the
  /// Undo pedal does there.
  void undo(int channel) {
    final control = context.read<ControlCubit>();
    if (control.state.mode == InteractionMode.peel) {
      final undone = context.l10n.a11yUndone;
      control.undoPeel(onUndone: () => _announce(undone));
      return;
    }
    if (_isCapturing(channel)) return;
    context.read<LooperBloc>().add(LooperUndoPressed(channel));
    _announce(context.l10n.a11yUndone);
  }

  /// Redoes the last undone layer on [channel] and announces it (skipped, like
  /// [undo], while the track is actively capturing). In Peel the controls run
  /// it, so a layer it peels again is one the Undo there brings back.
  void redo(int channel) {
    if (_isCapturing(channel)) return;
    final control = context.read<ControlCubit>();
    if (control.state.mode == InteractionMode.peel) {
      control.redo(channel);
    } else {
      context.read<LooperBloc>().add(LooperRedoPressed(channel));
    }
    _announce(context.l10n.a11yRedone);
  }

  bool _isCapturing(int channel) {
    final tracks = context.read<LooperBloc>().state.tracks;
    return channel >= 0 &&
        channel < tracks.length &&
        tracks[channel].isCapturing;
  }

  /// Cycles Tracks → Mute → FX → Custom and announces the selected mode.
  /// Keyboard navigation keeps every mode reachable independently of the
  /// configured Mode pedal Press and Hold.
  void toggleMode() {
    final overlay = context.read<ControlCubit>()..toggleMode();
    final l10n = context.l10n;
    _announce(switch (overlay.state.mode) {
      InteractionMode.record => l10n.plateStateRecord,
      InteractionMode.mute => l10n.plateStateMute,
      InteractionMode.fx => l10n.a11yModeFx,
      InteractionMode.custom => l10n.a11yModeCustom,
      InteractionMode.mixer => l10n.actionModeMixer,
      InteractionMode.fade => l10n.actionModeFade,
      InteractionMode.reverse => l10n.actionModeReverse,
      InteractionMode.speed => l10n.actionModeSpeed,
      InteractionMode.transpose => l10n.actionModeTranspose,
      InteractionMode.tempo => l10n.actionModeTempo,
      InteractionMode.bounce => l10n.actionModeBounce,
      InteractionMode.backing => l10n.actionModeBacking,
      InteractionMode.peel => l10n.actionModePeel,
      InteractionMode.tuner => l10n.actionModeTuner,
      InteractionMode.multiply => l10n.actionModeMultiply,
      InteractionMode.divide => l10n.actionModeDivide,
      InteractionMode.sessions => l10n.actionModeSessions,
    });
  }

  /// Announces the state an FX-chain toggle on [channel] lands in.
  ///
  /// Reads the track's effects as the bloc's state holds them, before the
  /// toggle, and announces what it lands in.
  void announceFxChainToggle(int channel) {
    final state = context.read<LooperBloc>().state;
    final track = state.tracks
        .where((track) => track.channel == channel)
        .firstOrNull;
    final enabled = track == null || trackEffectsOn(track, state.fxHeld);
    _announce(
      enabled
          ? context.l10n.a11yTrackFxChainOff
          : context.l10n.a11yTrackFxChainOn,
    );
  }

  /// Announces a transient state change to assistive tech (WCAG 4.1.3). The
  /// tracks surface is otherwise silent — state lives in colour and meter
  /// fills a screen-reader cannot perceive.
  void _announce(String message) {
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        message,
        Directionality.of(context),
      ),
    );
  }

  /// Whether an instrument plays [key] from the computer keyboard; the
  /// first time per key, a passing message says which one.
  bool _claimedByInstrument(LogicalKeyboardKey key) {
    final keys = context.read<ComputerKeysCubit?>();
    final label = computerKeyLabel(key);
    final owner = label == null ? null : keys?.state.claims[label];
    if (keys == null || label == null || owner == null) return false;
    if (keys.state.untold(label)) {
      keys.markTold(label);
      context.read<NoticesCubit>().show(
        Notice(
          id: AppNoticeId.instruments,
          title: (l10n) => l10n.instrumentsKeyClaimed(label, owner.name),
        ),
      );
    }
    return true;
  }

  /// The tracks keyboard map. Plain keys are consumed (so macOS does not
  /// beep) and dispatched to the looper; modifier combos other than undo/redo
  /// pass through to OS / menu shortcuts.
  ///
  /// Every mode: `M` cycle mode · `S` settings · `G` signal ·
  /// `Space` play/pause all · `C` clear all · `A` arm/disarm performance
  /// recording · `Cmd/Ctrl+Z` undo · `Cmd/Ctrl+Y` (or `Shift+Z`) redo ·
  /// `Cmd/Ctrl+Shift+C` undo clear-all (whole-rig restore).
  /// Record mode: `1`–`8` select · `R` record/overdub · `P` play/pause.
  /// Mute mode: `1`–`8` select + mute/unmute.
  /// FX mode: `1`–`8` select + toggle that track's FX chain.
  /// Custom mode: `1`–`8` select without invoking a footswitch assignment.
  ///
  /// Kept in sync with `shortcuts_help_sheet.dart` by contract: a row added
  /// here is added there in the same change, or the legend starts lying.
  KeyEventResult handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // Let Tab / Shift+Tab fall through so keyboard focus can traverse into the
    // interactive track tiles, mode toggle, and bank switch (WCAG 2.1.2 / 2.4.3)
    // — otherwise the catch-all "swallow plain keys" below would trap focus.
    if (key == LogicalKeyboardKey.tab) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    // A key an instrument plays from the computer keyboard (#1197 D9) is not
    // a shortcut while it plays one: it goes on to the instruments' handler
    // above, and the first press says which instrument has it.
    if (!keyboard.isMetaPressed &&
        !keyboard.isControlPressed &&
        !keyboard.isAltPressed &&
        _claimedByInstrument(key)) {
      return KeyEventResult.ignored;
    }
    final bloc = context.read<LooperBloc>();
    final overlay = context.read<ControlCubit>();
    final mode = overlay.state.mode;
    final l10n = context.l10n;
    final selected = overlay.state.cursor;

    // `?` (Shift+/) opens the keyboard-shortcut legend — the same discoverable
    // help the chrome's keyboard button surfaces, for pointer-free users.
    if ((key == LogicalKeyboardKey.slash && keyboard.isShiftPressed) ||
        event.character == '?') {
      unawaited(showShortcutsHelp(context));
      return KeyEventResult.handled;
    }

    if (keyboard.isMetaPressed || keyboard.isControlPressed) {
      // `⌘⇧C` mirrors `C` (clear-all): the whole-rig undo-clear-all. Checked
      // before `⌘Z` so the Shift modifier is not read as a redo request.
      if (key == LogicalKeyboardKey.keyC && keyboard.isShiftPressed) {
        undoClearAll();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyZ) {
        if (keyboard.isShiftPressed) {
          redo(selected);
        } else {
          undo(selected);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyY) {
        redo(selected);
        return KeyEventResult.handled;
      }
      // Cmd/Ctrl+S writes back to the open session, or saves a rig that has
      // none as the next New session (plan D4).
      if (key == LogicalKeyboardKey.keyS) {
        unawaited(context.read<SessionCubit>().save());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored; // let OS / menu shortcuts through
    }

    if (mode == InteractionMode.sessions) {
      // The face goes back to the mode it was entered from, as MODE does.
      if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.keyM) {
        overlay.activateFootSessionsPedal(PedalButton.mode);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (mode == InteractionMode.mixer ||
        mode == InteractionMode.fade ||
        mode == InteractionMode.reverse ||
        mode == InteractionMode.speed ||
        mode == InteractionMode.transpose ||
        mode == InteractionMode.tempo ||
        mode == InteractionMode.bounce ||
        mode == InteractionMode.backing ||
        mode == InteractionMode.peel ||
        mode == InteractionMode.tuner ||
        mode.isLength) {
      if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.keyM) {
        overlay.exitMode();
        return KeyEventResult.handled;
      }
      // Let focused Material controls activate through the ancestor Shortcuts.
      // Plain transport/digit keys still belong to this separate flow.
      if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space) {
        return node.hasPrimaryFocus
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      if (key != LogicalKeyboardKey.keyS) return KeyEventResult.handled;
    }

    // Common to both modes.
    if (key == LogicalKeyboardKey.keyM) {
      toggleMode();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      unawaited(openSegnoSettings());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyG) {
      unawaited(openSound());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.space) {
      // Mirror the on-screen toggle: stop when active, otherwise play — but
      // only when something would actually sound. Swallow the key regardless
      // so a blocked play does not beep.
      final active = anyActive(bloc.state);
      if (active || anyPlayable(bloc.state)) {
        togglePlayAll(playing: active);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyC) {
      clearAll();
      return KeyEventResult.handled;
    }
    final fxInputs =
        mode == InteractionMode.fx &&
        overlay.state.footFx.domain == FootMixerDomain.inputs;
    if (key == LogicalKeyboardKey.keyB) {
      // Bank's press on FX mode's Inputs turns their page.
      if (fxInputs) {
        overlay.nextFootFxPage();
        return KeyEventResult.handled;
      }
      final nextBank = overlay.state.activeBank == 0 ? 1 : 0;
      // Reveals the other bank and keeps the selection — the pedal BANK
      // footswitch semantics, via the same intent (#1960).
      overlay.toggleBank();
      _announce(l10n.a11yBankSelected(String.fromCharCode(0x41 + nextBank)));
      return KeyEventResult.handled;
    }
    // `U` undoes the latest overdub pass; past the base recording the track
    // empties (redo can reinstate it layer by layer).
    if (key == LogicalKeyboardKey.keyU) {
      undo(selected);
      return KeyEventResult.handled;
    }
    // `A` arms/disarms performance recording — routes through the same
    // repository call the toolbar button dispatches, so the two paths never
    // drift.
    if (key == LogicalKeyboardKey.keyA) {
      unawaited(context.read<PerformanceRecorderCubit>().toggleArm());
      return KeyEventResult.handled;
    }

    // Number keys 1–8 select a track (auto-revealing its bank). In mute mode
    // they also toggle mute on that track; in FX mode they are the keyboard
    // twin of the FX face's track switches: key N is switch ((N-1) % 4) + 1
    // in bank (N-1) ~/ 4, and runs that switch's FX binding there (#1229
    // review L2). An unbound switch toggles the track's effects, as its
    // footswitch does.
    final digit = _digitOf(key);
    if (digit != null) {
      final channel = digit - 1;
      // On FX mode's Inputs, 1–4 are the four track pedals over the page in
      // view, and the selected track stays.
      if (fxInputs) {
        if (channel < ControlState.tracksPerBank) {
          overlay.activateFootFxPedal(
            PedalButton.values[PedalButton.track1.index + channel],
          );
        }
        return KeyEventResult.handled;
      }
      if (channel <= 7) {
        overlay.selectTrack(channel); // moves the cursor and reveals its bank
        switch (mode) {
          case InteractionMode.record:
            break;
          case InteractionMode.mute:
            bloc.add(LooperMuteToggled(channel));
          case InteractionMode.fx:
            final button =
                PedalButton.values[PedalButton.track1.index + channel % 4];
            final bank = channel ~/ ControlState.tracksPerBank;
            // A chain held off for room is refused with a notice there.
            final held = fxChainsWith(
              bloc.state,
              FxAddress(stage: FxStage.track, index: channel),
            ).any(bloc.state.fxHeld.contains);
            if (held ||
                overlay.state.bindings.lookup(button, bank: bank) != null) {
              overlay.activateFootFxPedal(button);
              break;
            }
            announceFxChainToggle(channel);
            overlay.toggleTrackChain(channel);
          case InteractionMode.mixer:
          case InteractionMode.fade:
          case InteractionMode.reverse:
          case InteractionMode.speed:
          case InteractionMode.transpose:
          case InteractionMode.tempo:
          case InteractionMode.bounce:
          case InteractionMode.backing:
          case InteractionMode.peel:
          case InteractionMode.tuner:
          case InteractionMode.multiply:
          case InteractionMode.divide:
          case InteractionMode.sessions:
            break;
          case InteractionMode.custom:
            // Selection only: what a control does in Custom controls is
            // assigned per FOOTSWITCH, and a digit key is not one.
            break;
        }
      }
      return KeyEventResult.handled;
    }

    // Record-mode actions on the selected track.
    if (mode == InteractionMode.record) {
      if (key == LogicalKeyboardKey.keyR) {
        bloc.add(LooperRecordPressed(selected));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyP) {
        final track = bloc.state.tracks.firstWhere(
          (t) => t.channel == selected,
          orElse: () => const Track(),
        );
        final playing =
            track.state == TrackState.playing ||
            track.state == TrackState.overdubbing ||
            track.state == TrackState.recording;
        bloc.add(
          playing ? LooperStopPressed(selected) : LooperPlayPressed(selected),
        );
        _announce(playing ? l10n.a11yStopped : l10n.a11yPlaying);
        return KeyEventResult.handled;
      }
    }

    // Swallow other plain keys so macOS does not beep.
    return KeyEventResult.handled;
  }

  /// Maps a `1`–`8` digit key to its number, or `null`. Digit keys have
  /// sequential key ids (ASCII `'1'`–`'8'`), so a range check avoids a map
  /// keyed on the (non-primitive-equality) [LogicalKeyboardKey].
  int? _digitOf(LogicalKeyboardKey key) {
    final id = key.keyId;
    if (id >= LogicalKeyboardKey.digit1.keyId &&
        id <= LogicalKeyboardKey.digit8.keyId) {
      return id - LogicalKeyboardKey.digit0.keyId;
    }
    return null;
  }
}

/// Says the last session action's outcome in the top bar (#1562): a
/// confirmation when it worked (saying so when a load converted an older
/// session), a warning for the known refusals (sample-rate mismatch, a newer
/// or unconvertible manifest version), falling back to the raw message
/// otherwise. Wired as the `TracksView`'s session [BlocListener].
void showSessionOutcome(BuildContext context, SessionState state) {
  final notices = context.read<NoticesCubit>();
  // Read when it can be used: the Undo outlives the view that showed it.
  final session = state.droppedAudio == DroppedAudio.undoable
      ? context.read<SessionCubit>()
      : null;
  // First, so the outcome goes up over it and this is said whole after it: a
  // detailed message another one covers waits its turn.
  final keptApart = sessionKeptApartNotice(state);
  if (keptApart != null) notices.show(keptApart);
  if (state.status == SessionStatus.failure &&
      state.error == SessionError.saveFailed) {
    unawaited(_showSaveFailed(notices, context.read<StorageCubit>(), state));
    return;
  }
  final notice = sessionOutcomeNotice(
    state,
    holdsBounce: context.read<LooperRepository>().holdsBounce,
    undoDroppedAudio: session == null
        ? null
        : () {
            notices.clear(AppNoticeId.sessionAudioDropped);
            unawaited(session.undoDroppedAudio());
          },
  );
  if (notice != null) notices.show(notice);
}

/// Says that a save failed at once, and that Internal is nearly full with it
/// (SEG-174). Its space is read on occasions only, so it is read now, and the
/// message still on screen is said again when the reading changes it.
Future<void> _showSaveFailed(
  NoticesCubit notices,
  StorageCubit storage,
  SessionState state,
) async {
  final low = storage.state.lowInternalSpace;
  final notice = sessionOutcomeNotice(state, lowInternalSpace: low)!;
  notices.show(notice);
  await storage.refresh();
  if (notices.isClosed || storage.state.lowInternalSpace == low) return;
  if (!identical(notices.state.message?.notice, notice)) return;
  notices.show(sessionOutcomeNotice(state, lowInternalSpace: !low)!);
}

/// The message for an action that left the outgoing session as it was, since
/// the rig held less audio, and saved the rig as a session of its own
/// (SEG-138), or null when it did not. A message of its own beside the
/// outcome's, so neither takes the other's room.
Notice? sessionKeptApartNotice(SessionState state) {
  final apart = state.savedApart;
  if (apart == null) return null;
  return Notice(
    id: AppNoticeId.sessionKeptApart,
    title: (l10n) => l10n.sessionKeptApart(apart.session, apart.changes),
    detailed: true,
  );
}

/// The message for a settled session action, or null when the outcome is
/// shown elsewhere (the Library's own result, a boot recovery).
///
/// A Save that dropped the open session's audio (SEG-110) says so, with
/// [undoDroppedAudio] as its Undo while the takes can still come back. With
/// [holdsBounce], a Save says that a Bounce's Undo and Redo stay out of it. A
/// failed save says with [lowInternalSpace] that Internal is nearly full.
Notice? sessionOutcomeNotice(
  SessionState state, {
  bool holdsBounce = false,
  VoidCallback? undoDroppedAudio,
  bool lowInternalSpace = false,
}) {
  Notice confirm(NoticeText title, {NoticeText? body}) => Notice(
    id: AppNoticeId.session,
    tone: NoticeTone.success,
    title: title,
    body: body,
    detailed: body != null,
  );
  Notice refuse(NoticeText title, {NoticeText? body, NoticeAction? action}) =>
      Notice(
        id: AppNoticeId.session,
        tone: NoticeTone.warning,
        title: title,
        body: body,
        action: action,
      );
  String notKept(AppLocalizations l10n) => l10n.sessionSavedBounceNotKept;
  final bounceNotKept = holdsBounce ? notKept : null;
  final name = state.currentSessionName ?? '';
  switch (state.status) {
    case SessionStatus.success:
      switch (state.outcome) {
        case SessionOutcome.saved when state.droppedAudio != null:
          final undoable =
              state.droppedAudio == DroppedAudio.undoable &&
              undoDroppedAudio != null;
          return Notice(
            id: AppNoticeId.sessionAudioDropped,
            tone: NoticeTone.warning,
            title: (l10n) => l10n.sessionSavedWithoutAudio,
            action: undoable
                ? NoticeAction(
                    id: AppNoticeId.sessionAudioDroppedUndo,
                    icon: NoticeIcon.undo,
                    label: (l10n) => l10n.sessionSavedWithoutAudioUndo,
                    onPressed: undoDroppedAudio,
                  )
                : null,
          );
        case SessionOutcome.saved:
          return confirm((l10n) => l10n.sessionSaved, body: bounceNotKept);
        // A quick Save with no open session names the session itself (plan
        // D4); the message says which name it took.
        case SessionOutcome.savedAs:
          return confirm(
            (l10n) => l10n.sessionSavedAs(name),
            body: bounceNotKept,
          );
        case SessionOutcome.loaded:
          final conversion = state.conversion;
          if (conversion == null) {
            return confirm((l10n) => l10n.sessionOpened(name));
          }
          return confirm(
            (l10n) => conversion.written
                ? l10n.sessionLoadedConverted
                : l10n.sessionLoadedConvertedUnsaved,
            body: (l10n) => sessionConversionDetail(l10n, conversion),
          );
        // The stage's header names the new session (19/06); nothing over it,
        // unless a template's track names could not be written (#1513).
        case SessionOutcome.newLoop when state.trackNamesNotSaved:
          return refuse((l10n) => l10n.sessionTrackNamesNotSaved);
        // A New session asked by foot had no sheet to say the session stays
        // (19/02), so the stage says it, when a session was saved.
        // [sessionKeptApartNotice] says it when the rig was saved apart.
        case SessionOutcome.newLoop
            when state.keptSessionName != null && state.savedApart == null:
          final kept = state.keptSessionName!;
          return Notice(
            id: AppNoticeId.session,
            title: (l10n) => l10n.libraryNewLoopStays(kept),
          );
        // The catalog outcomes happen in the Library, which shows its own
        // result.
        case SessionOutcome.newLoop:
        case SessionOutcome.renamed:
        case SessionOutcome.deleted:
        case SessionOutcome.duplicated:
        case SessionOutcome.moved:
        case SessionOutcome.folderCreated:
        case SessionOutcome.folderRenamed:
        case SessionOutcome.folderDeleted:
        case SessionOutcome.faceListChanged:
        case null:
          return null;
      }
    case SessionStatus.failure:
      final busy = state.refusedBy?.name ?? 'other';
      final details = state.errorMessage ?? '';
      // An Open's refusal names its session: from the Sessions face the
      // player cannot see the Library row that refused (#1910).
      final target = state.sessions
          .where((summary) => summary.id == state.failedSessionId)
          .firstOrNull
          ?.name;
      String loadFailed(AppLocalizations l10n) => target == null
          ? l10n.sessionLoadFailed
          : l10n.sessionOpenFailed(target);
      return switch (state.error) {
        SessionError.sampleRateMismatch => refuse(
          loadFailed,
          body: (l10n) => l10n.sessionLoadSampleRate,
          action: NoticeAction(
            id: AppNoticeId.sessionOpenSetup,
            label: (l10n) => l10n.deviceLostBannerAction,
            onPressed: () => unawaited(openDeviceSettings()),
          ),
        ),
        SessionError.unsupportedVersion => refuse(
          loadFailed,
          body: (l10n) => l10n.sessionLoadNewer,
        ),
        SessionError.unconvertible => refuse(
          loadFailed,
          body: (l10n) => l10n.sessionLoadUnconvertible,
        ),
        SessionError.modeMismatch => refuse(
          loadFailed,
          body: (l10n) => l10n.sessionLoadModeMismatch,
        ),
        SessionError.audioDamaged => refuse(
          loadFailed,
          body: (l10n) => l10n.sessionLoadAudioDamaged,
        ),
        // The boot recovery stands as a must-act message of its own.
        SessionError.bootPersistence => null,
        SessionError.busy => refuse((l10n) => l10n.operationBusy(busy)),
        SessionError.saveFailed when lowInternalSpace => refuse(
          (l10n) => l10n.sessionSaveFailedLowSpace,
        ),
        SessionError.saveFailed => refuse((l10n) => l10n.librarySaveFailed),
        SessionError.currentSessionProtected => refuse(
          (l10n) => l10n.libraryDeleteCurrentRefused,
        ),
        SessionError.folderNotEmpty => refuse(
          (l10n) => l10n.libraryFolderNotEmpty,
        ),
        SessionError.captureInProgress => refuse(
          (l10n) => l10n.libraryTakeStillRunning,
        ),
        SessionError.audioNotRestored => refuse(
          (l10n) => l10n.sessionAudioNotRestored,
        ),
        SessionError.templateDoesNotFit => refuse(
          (l10n) => l10n.sessionTemplateDoesNotFit,
        ),
        SessionError.templateInputsChanged => refuse(
          (l10n) => l10n.sessionTemplateInputsChanged,
        ),
        // The new session started all the same, so a foot's New session still
        // says which session it kept.
        SessionError.newLoopNotSaved => refuse(
          (l10n) => l10n.sessionNewLoopNotSaved(name),
          body: switch (state.keptSessionName) {
            final kept? => (l10n) => l10n.libraryNewLoopStays(kept),
            null => null,
          },
        ),
        SessionError.corruptLayers when target != null => refuse(
          loadFailed,
          body: (l10n) => l10n.sessionLayersUnreadable(target),
        ),
        // A taken name is answered inside the Library's name sheet; here it
        // falls back to the generic error.
        SessionError.nameCollision ||
        SessionError.folderNameCollision ||
        SessionError.corruptLayers ||
        SessionError.unknown ||
        null => refuse((l10n) => l10n.sessionErrorGeneric(details)),
      };
    case SessionStatus.idle:
    case SessionStatus.working:
      return null;
  }
}

/// Why an arm was refused while [busy] is in flight, and when Capture is
/// available again (#1633).
String perfArmBusyText(AppLocalizations l10n, PerformanceArmBusy busy) =>
    switch (busy) {
      PerformanceArmBusy.finalizing => l10n.perfArmBusySaving,
      PerformanceArmBusy.rendering => l10n.perfArmBusyRendering,
    };

/// Says why a Capture press was refused while the last take is still being
/// saved or rendered: the press counted on the finishing state's `refusal`,
/// with its reason in `refusedWith` (#1633). Wired as the `TracksView`'s
/// second performance [BlocListener].
void onPerformanceArmRefusedWhileFinishing(
  BuildContext context,
  PerformanceRecorderState state,
) {
  final refusal = switch (state) {
    PerformanceRecorderFinalizing(:final refusedWith) ||
    PerformanceRecorderRendering(:final refusedWith) => refusedWith,
    _ => null,
  };
  if (refusal == null) return;
  context.read<NoticesCubit>().show(
    Notice(
      id: AppNoticeId.performance,
      tone: NoticeTone.warning,
      title: (l10n) => l10n.perfArmRefused,
      body: (l10n) => switch (refusal) {
        PerformanceArmBusyRefusal(:final busy) => perfArmBusyText(l10n, busy),
        PerformanceArmGuardRefusal(:final refusal) => l10n.operationBusy(
          refusal.blockers.first.kind.name,
        ),
      },
    ),
  );
}

/// Reacts to a settled [PerformanceRecorderCubit] transition: says in the
/// band that a take was saved, or why a take did not start or was not
/// kept. Boot-time crash salvage opens
/// nothing here: it recovers silently in the repository (D-SALVAGE, #679);
/// only a press refused while it runs is answered (#1633).
/// Wired as the `TracksView`'s performance [BlocListener].
void onPerformanceRecorderState(
  BuildContext context,
  PerformanceRecorderState state,
) {
  void say(
    NoticeText title, {
    NoticeTone tone = NoticeTone.warning,
    NoticeText? body,
    NoticeAction? action,
    bool detailed = false,
    bool explains = false,
    bool delivered = false,
  }) {
    // The stage can be gone by the time a held notice shows.
    final notices = context.read<NoticesCubit>();
    final hold = context.read<SavedNoticeHold>();
    void show() => notices.show(
      Notice(
        id: AppNoticeId.performance,
        tone: tone,
        title: title,
        body: body,
        action: action,
        detailed: detailed,
        explains: explains,
      ),
    );
    // What is said about a delivered take waits until the band's pill has
    // gone (SEG-242); any other says itself now, after a held one.
    if (delivered) {
      hold.show(show);
    } else {
      hold.flush();
      show();
    }
  }

  // A refused arm has to say so. Silently doing nothing is indistinguishable
  // from a dead control, and the operator would simply press again (#640).
  if (state is PerformanceRecorderIdle && state.lowDiskBlocked) {
    say((l10n) => l10n.perfLowDiskBlocked);
    return;
  }
  if (state is PerformanceRecorderIdle && state.driveUnavailable) {
    say((l10n) => l10n.perfArmDriveUnavailable);
    return;
  }
  // Refused at its commit by an operation in flight (#1198): nothing needs
  // doing beyond waiting for it.
  final refusedBy = state is PerformanceRecorderIdle ? state.refusedBy : null;
  if (refusedBy != null) {
    say(
      (l10n) => l10n.perfArmRefused,
      body: (l10n) => l10n.operationBusy(refusedBy.name),
    );
    return;
  }
  // Refused while a take finalizes, recovers or renders (#1633): say which,
  // and that Capture comes back when it ends.
  final busyWith = state is PerformanceRecorderIdle ? state.busyWith : null;
  if (busyWith != null) {
    say(
      (l10n) => l10n.perfArmRefused,
      body: (l10n) => perfArmBusyText(l10n, busyWith),
    );
    return;
  }
  // A stopped take that could not be saved or finished says so, and that
  // Capture is available again (#1639).
  final takeFailed = state is PerformanceRecorderIdle ? state.takeFailed : null;
  if (takeFailed != null) {
    say(
      (l10n) => switch (takeFailed) {
        PerformanceTakeFailure.notSaved => l10n.perfTakeNotSaved,
        PerformanceTakeFailure.notFinished => l10n.perfTakeNotFinished,
        PerformanceTakeFailure.driveLost => l10n.perfStoppedVolumeLost,
      },
      // Said after the Power screen too, if that is up.
      explains: true,
    );
    return;
  }
  // A take the boot salvage could not recover must not just vanish from
  // view: say so; its files are kept (#1198). Said at every start while it
  // stays so, with Try again: a salvage the app did not survive is not
  // started again on its own (#1747).
  if (state is PerformanceRecorderIdle && state.notRecovered > 0) {
    final count = state.notRecovered;
    final recorder = context.read<PerformanceRecorderCubit>();
    final notices = context.read<NoticesCubit>();
    say(
      (l10n) => l10n.perfTakesNotRecovered(count),
      body: (l10n) => l10n.perfTakesNotRecoveredBody(count),
      action: NoticeAction(
        label: (l10n) => l10n.consoleTryAgain,
        onPressed: () =>
            unawaited(retryRecoveryWithNotices(recorder, notices, count)),
      ),
    );
    return;
  }
  // While a take is written the band's timer says so (SEG-232); nothing
  // opens over the stage.
  if (state is! PerformanceRecorderCompleted) return;
  if (state.discarded) {
    say((l10n) => l10n.perfDiscarded, tone: NoticeTone.neutral);
    return;
  }
  final result = state.result;
  // A take that stopped on its own is said when the player is back
  // (PerformanceAutoStopNotice).
  if (result == null || result is PerformanceRecordStoppedEarly) return;
  // Saved (`Performance recording: saved`): the take's length and tracks,
  // and the way to the Library, where it is renamed or deleted. One that
  // did not come out whole, or that dropped frames, says that instead.
  final duration = state.duration;
  final recorded = {for (final t in state.tracks) ?t.group}.length;
  say(
    (l10n) => switch (result) {
      PerformanceRecordPartial() => l10n.perfPartial,
      _ when state.hadGlitch => l10n.perfCaptureGlitch,
      _ => l10n.perfSaved,
    },
    tone: result is PerformanceRecordDone && !state.hadGlitch
        ? NoticeTone.success
        : NoticeTone.warning,
    body: duration == null
        ? null
        : (l10n) => perfSavedFacts(l10n, duration, recorded),
    action: NoticeAction(
      label: (l10n) => l10n.stageLibrary,
      onPressed: () => unawaited(openLibrary(recording: result.path)),
    ),
    // Kept until read: an Open or New session's own notice arrives around
    // the same time and would replace it unread, and a take that did not
    // come out whole has to be seen.
    detailed:
        state.endedBySessionChange ||
        result is! PerformanceRecordDone ||
        state.hadGlitch,
    delivered: true,
  );
}

/// `6:12 · 4 tracks`: how long a saved take ran, `1:15:04` past the hour,
/// and the looper tracks it recorded, when it recorded any.
String perfSavedFacts(AppLocalizations l10n, Duration duration, int tracks) {
  final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
  final length = duration.inHours > 0
      ? '${duration.inHours}:'
            '${(duration.inMinutes % 60).toString().padLeft(2, '0')}:$seconds'
      : '${duration.inMinutes}:$seconds';
  return tracks == 0 ? length : l10n.perfSavedFacts(length, tracks);
}

/// Try again on the notice that says [count] takes could not be recovered
/// (#1747): says the salvage has started, in the failure's place, and that
/// the takes were recovered when none is left. A take still not recovered
/// is said again by the recorder's settled state.
Future<void> retryRecoveryWithNotices(
  PerformanceRecorderCubit recorder,
  NoticesCubit notices,
  int count,
) async {
  notices.show(
    Notice(
      id: AppNoticeId.performance,
      title: (l10n) => l10n.perfTakesRecovering(count),
    ),
  );
  await recorder.retryRecovery();
  final settled = recorder.state;
  if (settled is PerformanceRecorderIdle &&
      !settled.recovering &&
      settled.notRecovered == 0) {
    notices.show(
      Notice(
        id: AppNoticeId.performance,
        tone: NoticeTone.success,
        title: (l10n) => l10n.perfTakesRecovered(count),
      ),
    );
  }
}

/// The detail of a session converted from an older version: whether the
/// original was kept beside it, then one sentence for each audible change
/// the conversion made.
String sessionConversionDetail(
  AppLocalizations l10n,
  SessionConversionNotice notice,
) => [
  if (notice.written)
    l10n.sessionConvertedKept
  else
    l10n.sessionConvertedNotWritten,
  if (notice.changes.contains(SessionConversionChange.masterEffectsMoved))
    l10n.sessionConvertedMasterMoved,
  if (notice.changes.contains(SessionConversionChange.monitorLevelLowered))
    l10n.sessionConvertedMonitorLowered,
  if (notice.changes.contains(SessionConversionChange.tempoFromLoop))
    l10n.sessionConvertedTempoFromLoop,
].join(' ');
