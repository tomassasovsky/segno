import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/power_off/power_host.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/common/question_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/usb_update_page.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/free_drives_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:storage_repository/storage_repository.dart';

/// Setup > Updates, the SetupUpdates board: This version on the left (the
/// state's mark, the version, one sentence, and the state's actions), and on
/// the right Check for updates, Update channel and This console.
///
/// **Nothing downloads until asked.** Check automatically only looks; the
/// offer is one button to accept it, and Install and restart is the power
/// flow's restart, which refuses during a take and saves the session first.
///
/// **A finished download restarts by itself.** It was asked for to be
/// installed, so once it is ready the restart follows after [restartDelay],
/// counted down on the page with a Cancel (SEG-271). Only a download that
/// ends while this page is on show counts down, and only when the restart
/// would interrupt and ask nothing: no loop or backing playing, no take, and
/// no unnamed session with something in it.
///
/// **Failures are said, not hidden.** An install cut off by a crash or a
/// power loss comes back as Update paused, and a staged build that did not
/// start leaves a notice naming both versions until it is dismissed.
///
/// **The encoder lands on the next thing to do.** Each state's one action
/// takes focus when the state arrives, so a flow that runs for minutes never
/// leaves focus on a button that has gone.
class UpdatesSettingsPage extends StatefulWidget {
  /// Creates an [UpdatesSettingsPage].
  const new({super.key});

  /// How long a finished download waits before it restarts by itself.
  static const Duration restartDelay = Duration(seconds: 10);

  @override
  State<UpdatesSettingsPage> createState() => _UpdatesSettingsPageState();
}

class _UpdatesSettingsPageState extends State<UpdatesSettingsPage>
    with SingleTickerProviderStateMixin {
  /// The part of [UpdatesSettingsPage.restartDelay] still to run: 1 at the
  /// start, 0 when it restarts. Its length holds with animations off, since
  /// it is a wait and not a movement.
  late final AnimationController _restart = AnimationController(
    vsync: this,
    duration: UpdatesSettingsPage.restartDelay,
    animationBehavior: AnimationBehavior.preserve,
  );

  /// Whether the restart is being counted down.
  bool _counting = false;

  /// The node of the current state's one action, which takes the encoder
  /// focus whenever the state changes.
  final FocusNode _next = FocusNode(debugLabel: 'UpdatesNext');

  /// The node of Install from USB, the action while a USB update runs. Its
  /// own, so the button keeps the focus when the player comes back from that
  /// page with a run going.
  final FocusNode _usb = FocusNode(debugLabel: 'UpdatesUsb');

  @override
  void initState() {
    super.initState();
    _restart
      ..addListener(_checkRestart)
      ..addStatusListener((status) {
        if (status != AnimationStatus.dismissed || !_counting) return;
        _stopRestart();
        requestRestart(context);
      });
    _focusNext();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Another page or a panel over this one: the player is doing something
    // else, and could not see the seconds.
    if (!(ModalRoute.isCurrentOf(context) ?? true)) _stopRestart();
  }

  /// Whether a restart now would stop nothing and ask nothing.
  bool get _restartIsQuiet {
    final rig = currentPowerSnapshot(context);
    return !rig.takeInFlight &&
        !rig.recording &&
        !rig.recordingEnding &&
        (rig.currentSessionName != null || !rig.sessionHasContent) &&
        !context.read<LooperBloc>().state.isPlaying &&
        !context.read<BackingCubit>().state.backing.player.playing;
  }

  void _startRestart() {
    if (!(ModalRoute.isCurrentOf(context) ?? true) || !_restartIsQuiet) return;
    setState(() => _counting = true);
    _restart.reverse(from: 1);
  }

  /// Leaves Install and restart waiting for a press.
  void _stopRestart() {
    if (!_counting) return;
    _restart.stop();
    setState(() => _counting = false);
  }

  /// Playing or recording during the countdown ends it.
  void _checkRestart() {
    if (_counting && !_restartIsQuiet) _stopRestart();
  }

  @override
  void dispose() {
    _restart.dispose();
    _next.dispose();
    _usb.dispose();
    super.dispose();
  }

  /// Moves the encoder to the current state's action once it is built.
  void _focusNext() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final next = context.read<UsbUpdateCubit>().state.runs ? _usb : _next;
      if (next.context == null || !next.canRequestFocus) return;
      // Not from under a sheet: the encoder would press the page behind it.
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
      next.requestFocus();
    });
  }

  /// Switches the channel. Experimental asks first, since its builds may be
  /// unstable; going back to Stable does not.
  Future<void> _setChannel({required bool experimental}) async {
    final cubit = context.read<UpdateCubit>();
    if (experimental) {
      if (cubit.state.channel == 'experimental') return;
      final l10n = context.l10n;
      final confirmed = await showConfirmSheet(
        context,
        sheetKey: const Key('updates_experimental_ask'),
        title: l10n.setupExperimentalAskTitle,
        body: l10n.setupExperimentalAskBody,
        confirmLabel: l10n.setupExperimentalAskConfirm,
      );
      if (!confirmed) return;
    }
    await cubit.setExperimentalChannel(value: experimental);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<UpdateCubit>().state;
    final cubit = context.read<UpdateCubit>();

    return MultiBlocListener(
      listeners: [
        BlocListener<UpdateCubit, UpdateState>(
          listenWhen: (previous, current) =>
              previous.phase != current.phase ||
              previous.failure != current.failure ||
              previous.usbInstalling != current.usbInstalling ||
              previous.raucInstalling != current.raucInstalling,
          listener: (_, _) => _focusNext(),
        ),
        BlocListener<UpdateCubit, UpdateState>(
          listenWhen: (previous, current) =>
              previous.phase == UpdatePhase.downloading &&
              current.phase == UpdatePhase.staged,
          listener: (_, _) => _startRestart(),
        ),
        BlocListener<UpdateCubit, UpdateState>(
          listenWhen: (previous, current) =>
              previous.phase == UpdatePhase.staged &&
              current.phase != UpdatePhase.staged,
          listener: (_, _) => _stopRestart(),
        ),
      ],
      child: SetupFrame(
        title: l10n.settingsUpdatesTitle,
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: BlocProvider(
                create: (context) => FreeDrivesCubit(
                  storage: context.read<StorageRepository>(),
                  guards: context.read<GuardRegistry>(),
                ),
                child: _ThisVersion(
                  state: state,
                  cubit: cubit,
                  next: _next,
                  usbNode: _usb,
                  restart: _counting ? _restart : null,
                  onCancelRestart: _stopRestart,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              // Scrolls only on a screen shorter than the console's.
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: IntrinsicHeight(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (state.supported) ...[
                            SetupBlock(
                              key: const Key('updates_automatic'),
                              title: l10n.setupCheckForUpdates,
                              help: l10n.setupCheckForUpdatesHelp,
                              children: [
                                SetupChoice<bool>(
                                  values: const [true, false],
                                  selected: state.autoCheck,
                                  label: (on) => on
                                      ? l10n.setupAutomatically
                                      : l10n.setupOnlyWhenIAsk,
                                  keyOf: (on) => Key(
                                    on
                                        ? 'updates_auto_check_on'
                                        : 'updates_auto_check_off',
                                  ),
                                  onChanged: (on) =>
                                      unawaited(cubit.setAutoCheck(value: on)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            // Locked mid-install rather than hidden:
                            // switching would abandon a bundle already
                            // half staged.
                            SetupBlock(
                              key: const Key('updates_channel'),
                              title: l10n.setupUpdateChannel,
                              help: l10n.setupUpdateChannelHelp,
                              children: [
                                SetupChoice<bool>(
                                  values: const [false, true],
                                  selected: state.channel == 'experimental',
                                  label: (experimental) => experimental
                                      ? l10n.setupExperimental
                                      : l10n.setupStable,
                                  keyOf: (experimental) => Key(
                                    experimental
                                        ? 'updates_channel_experimental'
                                        : 'updates_channel_production',
                                  ),
                                  onChanged: state.installInFlight
                                      ? null
                                      : (experimental) => unawaited(
                                          _setChannel(
                                            experimental: experimental,
                                          ),
                                        ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                          ],
                          Expanded(
                            child: SetupBlock(
                              key: const Key('updates_console'),
                              title: l10n.setupThisConsole,
                              gap: 0,
                              children: [
                                SetupLinkRow(
                                  key: const Key('updates_about_row'),
                                  label: l10n.setupAboutSegno,
                                  sub: l10n.setupAboutSegnoSub,
                                  onTap: () => unawaited(openAboutSettings()),
                                ),
                                SetupLinkRow(
                                  key: const Key('updates_controller_row'),
                                  label: l10n.setupPedalBoardFirmware,
                                  last: true,
                                  onTap: () =>
                                      unawaited(openControllerFirmware()),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// This version: the rolled-back notice when there is one, then, centred,
/// the state's mark, the version, one sentence, the download's progress,
/// and the buttons: Check now and Install from USB, then the state's own.
class _ThisVersion extends StatelessWidget {
  const new({
    required this.state,
    required this.cubit,
    required this.next,
    required this.usbNode,
    required this.restart,
    required this.onCancelRestart,
  });

  final UpdateState state;
  final UpdateCubit cubit;
  final FocusNode next;
  final FocusNode usbNode;

  /// The countdown to the restart, from 1 to 0; null when none runs.
  final Animation<double>? restart;
  final VoidCallback onCancelRestart;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final drive = state.stagedDrive;
    final driveFree =
        drive != null && context.watch<FreeDrivesCubit>().state.contains(drive);
    final usb = context.watch<UsbUpdateCubit>().state;
    final usbRuns = usb.runs;
    final offered = state.available;
    final offeredVersion = offered == null ? null : '${offered.version}';
    final megabytes = (offered?.size ?? 0) > 0
        ? (offered!.size / 1000000).round()
        : null;
    // One install at a time: a USB package, or one RAUC is still writing
    // for an earlier run (#1498), holds the online flow off.
    final installing = state.usbInstalling || state.raucInstalling;
    final busy =
        state.phase == UpdatePhase.checking ||
        state.phase == UpdatePhase.downloading ||
        installing;
    // Past the download RAUC is writing the slot, which cannot be stopped.
    final preparing = state.progress >= kUpdateInstallStartsAt;
    // The check is the state's action whenever the state has none of its own.
    final checkIsNext = switch (state.phase) {
      UpdatePhase.idle || UpdatePhase.upToDate || UpdatePhase.checking => true,
      UpdatePhase.error => switch (state.failure) {
        UpdateFailure.download || UpdateFailure.bootReadOnly => false,
        UpdateFailure.check || null => true,
      },
      _ => false,
    };

    final (
      _Mark? mark,
      String? title,
      String? meta,
      String? sentence,
      List<Widget> actions,
    ) = !state.supported
        ? (null, null, null, l10n.updatesUnsupportedBanner, <Widget>[])
        // A USB run goes on when the player leaves Install from USB, which
        // is where it is cancelled.
        : usbRuns
        ? (
            _Mark.download,
            switch (usb.phase) {
              UsbUpdatePhase.copying => l10n.updatesUsbCopying,
              UsbUpdatePhase.waiting => l10n.updatesPanelPaused,
              _ => l10n.updatesPanelPreparing,
            },
            _meta(l10n, usb.chosen?.version?.toString(), null),
            switch (usb.phase) {
              UsbUpdatePhase.copying => null,
              UsbUpdatePhase.waiting => l10n.updatesUsbWaiting,
              _ => l10n.updatesPagePreparing,
            },
            <Widget>[],
          )
        // RAUC is writing an install whose helper is gone (an app restart
        // mid-install, #1507): whatever the phase says, the install runs,
        // and it cannot be cancelled.
        : state.raucInstalling
        ? (
            _Mark.download,
            l10n.updatesPanelPreparing,
            _meta(l10n, state.interrupted?.toString(), null),
            l10n.updatesPageRaucInstalling,
            <Widget>[],
          )
        : switch (state.phase) {
            UpdatePhase.idle => (
              null,
              null,
              null,
              l10n.updatesPageIdle,
              <Widget>[],
            ),
            UpdatePhase.checking => (
              null,
              null,
              null,
              l10n.updatesCheckingLabel,
              <Widget>[],
            ),
            UpdatePhase.upToDate => (
              _Mark.upToDate,
              null,
              null,
              l10n.setupUpToDateSentence,
              <Widget>[],
            ),
            UpdatePhase.available => (
              _Mark.download,
              l10n.updatesPanelAvailable,
              _meta(l10n, offeredVersion, megabytes),
              offered?.notes.isNotEmpty ?? false ? offered!.notes : null,
              [
                SetupButton(
                  key: const Key('updates_download'),
                  focusNode: next,
                  primary: true,
                  label: l10n.updatesPageDownload,
                  onTap: () => unawaited(cubit.startDownload()),
                ),
              ],
            ),
            UpdatePhase.downloading => (
              _Mark.download,
              preparing
                  ? l10n.updatesPanelPreparing
                  : l10n.updatesPanelDownloading,
              _meta(l10n, offeredVersion, megabytes),
              preparing ? l10n.updatesPagePreparing : null,
              [
                if (!preparing)
                  SetupButton(
                    key: const Key('updates_cancel'),
                    focusNode: next,
                    label: l10n.updatesPageCancel,
                    onTap: () => unawaited(cubit.cancelDownload()),
                  ),
              ],
            ),
            UpdatePhase.staged => (
              _Mark.download,
              l10n.updatesPanelReady,
              _meta(l10n, offeredVersion, null),
              driveFree
                  ? '${l10n.updatesUsbRemoveDrive} '
                        '${l10n.updatesRestartBusySubtitle}'
                  : l10n.updatesRestartBusySubtitle,
              [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SetupButton(
                      key: const Key('updates_install_restart'),
                      focusNode: next,
                      primary: true,
                      label: l10n.updatesPageInstallRestart,
                      // The power flow's restart: refused during a take, an
                      // update install or a transfer, and the session is
                      // saved before the helper boots the new slot.
                      onTap: () {
                        onCancelRestart();
                        requestRestart(context);
                      },
                    ),
                    _Collapse(
                      axis: Axis.horizontal,
                      child: restart == null
                          ? null
                          : Padding(
                              padding: const EdgeInsets.only(left: 12),
                              child: SetupButton(
                                key: const Key('updates_cancel_restart'),
                                label: l10n.updatesPageCancel,
                                onTap: onCancelRestart,
                              ),
                            ),
                    ),
                  ],
                ),
              ],
            ),
            UpdatePhase.interrupted => (
              _Mark.failed,
              l10n.updatesPanelPaused,
              _meta(l10n, state.interrupted?.toString(), null),
              l10n.updatesPageInterrupted,
              [
                SetupButton(
                  key: const Key('updates_retry'),
                  focusNode: next,
                  primary: true,
                  label: l10n.updatesPageRetry,
                  onTap: () => unawaited(cubit.retryInterrupted()),
                ),
                SetupButton(
                  key: const Key('updates_discard'),
                  label: l10n.updatesPageCancel,
                  onTap: () => unawaited(cubit.discardInterrupted()),
                ),
              ],
            ),
            // A failed download is not a failed check: it names the download
            // and retries the download, where a failed check's retry is
            // Check now.
            UpdatePhase.error => switch (state.failure) {
              UpdateFailure.download => (
                _Mark.failed,
                l10n.updatesPanelAvailable,
                _meta(l10n, offeredVersion, megabytes),
                l10n.updatesPageDownloadFailed,
                <Widget>[
                  SetupButton(
                    key: const Key('updates_retry'),
                    focusNode: next,
                    primary: true,
                    label: l10n.updatesPageRetry,
                    onTap: () => unawaited(cubit.startDownload()),
                  ),
                ],
              ),
              // Retrying cannot help until a restart has run the boot-time
              // check that repairs the partition, so the action is the
              // restart, not a retry.
              UpdateFailure.bootReadOnly => (
                _Mark.failed,
                l10n.updatesPanelAvailable,
                _meta(l10n, offeredVersion, megabytes),
                l10n.updatesPageBootReadOnly,
                <Widget>[
                  SetupButton(
                    key: const Key('updates_restart'),
                    focusNode: next,
                    primary: true,
                    label: l10n.updatesPageRestart,
                    onTap: () => requestRestart(context),
                  ),
                ],
              ),
              UpdateFailure.check || null => (
                _Mark.failed,
                null,
                null,
                l10n.updatesPageCheckFailed,
                <Widget>[],
              ),
            },
          };
    final failed = mark == _Mark.failed;
    final version = state.currentVersion;
    final rollback = state.rollback;

    return SetupBlock(
      key: const Key('updates_status'),
      title: l10n.setupThisVersion,
      children: [
        if (rollback != null)
          InlineNotice(
            key: const Key('updates_rollback_notice'),
            message: l10n.updatesPageRollback(
              '${rollback.attempted}',
              '${rollback.restored}',
            ),
            action: SetupButton(
              key: const Key('updates_rollback_dismiss'),
              label: l10n.updatesPageDismiss,
              onTap: () => unawaited(cubit.dismissRollback()),
            ),
          ),
        if (usb.phase == UsbUpdatePhase.failed)
          InlineNotice(
            key: const Key('updates_usb_failed_notice'),
            message: usbUpdateFailure(l10n, usb),
            action: SetupButton(
              key: const Key('updates_usb_failed_dismiss'),
              label: l10n.updatesPageDismiss,
              onTap: context.read<UsbUpdateCubit>().back,
            ),
          ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (mark != null) ...[
                    _StatusMark(mark: mark),
                    const SizedBox(height: 16),
                  ],
                  if (version != null) ...[
                    Text(
                      l10n.setupSegnoVersion('$version'),
                      key: const Key('updates_installed'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 44,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (title != null) ...[
                    if (restart case final restart?)
                      _RestartTitle(restart: restart)
                    else
                      Text(
                        title,
                        key: const Key('updates_status_title'),
                        textAlign: TextAlign.center,
                        style: SetupText.blockTitle(context),
                      ),
                    const SizedBox(height: 8),
                  ],
                  if (meta != null) ...[
                    Text(
                      meta,
                      key: const Key('updates_status_meta'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 24, height: 1.2),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (sentence != null)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 720),
                      child: Text(
                        sentence,
                        key: const Key('updates_status_sentence'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 24,
                          height: 1.3,
                          color: failed
                              ? context.setupPalette.red
                              : context.setupPalette.muted,
                        ),
                      ),
                    ),
                  if (state.supported &&
                      (usbRuns
                          ? usb.phase == UsbUpdatePhase.installing
                          : state.phase == UpdatePhase.downloading)) ...[
                    const SizedBox(height: 24),
                    _ProgressBar(
                      label: title ?? '',
                      progress: usbRuns ? usb.progress : state.progress,
                    ),
                  ],
                  _Collapse(
                    axis: Axis.vertical,
                    child: restart == null
                        ? null
                        : Padding(
                            padding: const EdgeInsets.only(top: 24),
                            child: _RestartBar(restart: restart!),
                          ),
                  ),
                  if (state.supported) ...[
                    // The board's 16 px gap plus its 10 px top margin.
                    const SizedBox(height: 26),
                    // One helper at a time: while a USB package is copied
                    // or installed, or RAUC is still writing an earlier
                    // run's install, the online flow's actions hold off.
                    // Install from USB opens during its own run: Cancel is
                    // there.
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final action in [
                          ...actions,
                          SetupButton(
                            key: const Key('updates_check'),
                            focusNode: checkIsNext ? next : null,
                            label: l10n.setupCheckNow,
                            onTap: busy ? null : () => unawaited(cubit.check()),
                          ),
                        ])
                          _HeldOff(
                            held: installing,
                            dimmed: state.usbInstalling,
                            child: action,
                          ),
                        SetupButton(
                          key: const Key('updates_load_usb'),
                          focusNode: usbNode,
                          label: l10n.setupInstallFromUsb,
                          onTap: busy && !state.usbInstalling
                              ? null
                              : () => unawaited(openUsbUpdate()),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  static String? _meta(AppLocalizations l10n, String? version, int? mb) {
    if (version == null) return null;
    return mb == null
        ? l10n.updatesPageVersion(version)
        : l10n.updatesPageVersionSize(version, mb);
  }
}

/// An online action that takes no press or focus while [held], and is drawn
/// dimmed while [dimmed].
class _HeldOff extends StatelessWidget {
  const new({required this.held, required this.dimmed, required this.child});

  final bool held;
  final bool dimmed;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: held,
    child: ExcludeFocus(
      excluding: held,
      child: Opacity(opacity: dimmed ? 0.4 : 1, child: child),
    ),
  );
}

/// What This version's mark says.
enum _Mark { upToDate, download, failed }

/// The 140 px ring over the version: the green tick when up to date (the
/// board), the download arrow in white while a newer version is on offer or
/// on its way, and the red alert when something failed.
class _StatusMark extends StatelessWidget {
  const new({required this.mark});

  final _Mark mark;

  @override
  Widget build(BuildContext context) {
    final (color, glyph) = switch (mark) {
      _Mark.upToDate => (context.setupPalette.green, SetupGlyph.tick),
      _Mark.download => (context.setupPalette.ink, SetupGlyph.download),
      _Mark.failed => (context.setupPalette.red, SetupGlyph.alert),
    };
    return Container(
      key: Key('updates_mark_${mark.name}'),
      width: 140,
      height: 140,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 5),
      ),
      child: SetupGlyphIcon(glyph, size: 72, stroke: 2.6, color: color),
    );
  }
}

/// Shows [child], and closes over it when it goes, along [axis], so what
/// stands beside it moves over instead of jumping. At once with animations
/// off.
class _Collapse extends StatelessWidget {
  const new({required this.axis, required this.child});

  final Axis axis;
  final Widget? child;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Duration.zero,
    reverseDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220),
    switchOutCurve: Curves.easeInOutCubic,
    transitionBuilder: (child, animation) => SizeTransition(
      axis: axis,
      sizeFactor: animation,
      child: FadeTransition(opacity: animation, child: child),
    ),
    child: child ?? const SizedBox.shrink(),
  );
}

/// The whole seconds left of [restart], counting the one that is running.
int _secondsLeft(Animation<double> restart) =>
    (restart.value * UpdatesSettingsPage.restartDelay.inSeconds).ceil();

/// Restarting in 10 s, in the place of the state's title.
class _RestartTitle extends StatelessWidget {
  const new({required this.restart});

  final Animation<double> restart;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: restart,
    builder: (context, _) => AppText(
      context.l10n.updatesRestartCountdown(_secondsLeft(restart)),
      key: const Key('updates_status_title'),
      textAlign: TextAlign.center,
      style: SetupText.blockTitle(context),
    ),
  );
}

/// The time left before the restart: the download's bar, running out. It
/// steps by the second with animations off.
class _RestartBar extends StatelessWidget {
  const new({required this.restart});

  final Animation<double> restart;

  @override
  Widget build(BuildContext context) {
    final steps = MediaQuery.disableAnimationsOf(context);
    return ExcludeSemantics(
      child: AnimatedBuilder(
        animation: restart,
        builder: (context, _) => _Track(
          key: const Key('updates_restart_bar'),
          fill: steps
              ? _secondsLeft(restart) /
                    UpdatesSettingsPage.restartDelay.inSeconds
              : restart.value,
        ),
      ),
    );
  }
}

/// A bar and how much of it is filled.
class _Track extends StatelessWidget {
  const new({required this.fill, super.key});

  final double fill;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(6),
    child: SizedBox(
      height: 12,
      child: ColoredBox(
        color: context.setupPalette.track,
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: fill.clamp(0.0, 1.0),
            heightFactor: 1,
            child: ColoredBox(color: context.setupPalette.ink),
          ),
        ),
      ),
    ),
  );
}

/// The update's real progress: a track, its fill, and the percentage.
/// [label] says which stage it measures.
class _ProgressBar extends StatelessWidget {
  const new({required this.label, required this.progress});

  final String label;
  final double progress;

  @override
  Widget build(BuildContext context) {
    final percent = context.l10n.updatesPagePercent((progress * 100).round());
    return Semantics(
      label: label,
      value: percent,
      excludeSemantics: true,
      child: Row(
        children: [
          Expanded(
            child: _Track(key: const Key('updates_progress'), fill: progress),
          ),
          const SizedBox(width: 24),
          SizedBox(
            width: 88,
            child: AppText(
              percent,
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 24, height: 1),
            ),
          ),
        ],
      ),
    );
  }
}
