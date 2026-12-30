import 'dart:async';

import 'package:segno/app/app_notices.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/external_feedback_text.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:settings_repository/settings_repository.dart' show FadeUnit;

/// Says in the top bar what each external control did (SEG-116): a brief
/// confirmation, which the readout's band repeats.
///
/// One id for every external control, so the newest replaces the last in
/// place: a moving pedal's value stays up while it moves. Only a press that
/// has the keyboard play another instrument has its own, which the stage
/// leaves out: its band names the instrument (SEG-346). The countdown
/// waits [Notice.settle] after the last change, then runs for
/// [Notice.duration]. A moving expression pedal reports many times a second;
/// its message changes at most once an [interval], always ending on the
/// newest value, and each change starts that wait again. A press is said
/// at once.
class ExternalFeedbackNotices {
  /// Starts saying what [feedback] reports, in the notice centre.
  ///
  /// The track names are read when a message goes up. `rig` is read each
  /// time the message is drawn, and names an effect or a value the way the
  /// control catalogue does; `fadeUnit`, too, for a Fade time.
  new({
    required Stream<ExternalFeedback> feedback,
    required this._notices,
    required this._trackNames,
    required this._rig,
    required this._fadeUnit,
    this.interval = const Duration(milliseconds: 100),
  }) {
    _subscription = feedback.listen(_onFeedback);
  }

  /// The shortest time between two changes of the message.
  final Duration interval;

  final NoticesCubit _notices;
  final List<String> Function() _trackNames;
  final ControlRig Function() _rig;
  final FadeUnit Function() _fadeUnit;
  late final StreamSubscription<ExternalFeedback> _subscription;
  Timer? _timer;
  ExternalFeedback? _pending;

  void _onFeedback(ExternalFeedback feedback) {
    if (feedback.actions.isEmpty && (_timer?.isActive ?? false)) {
      _pending = feedback;
      return;
    }
    _pending = null;
    _show(feedback);
  }

  void _flush() {
    final pending = _pending;
    _pending = null;
    if (pending != null) _show(pending);
  }

  /// Whether what [feedback] says first is that the keyboard plays another
  /// instrument.
  static bool _changesInstrument(ExternalFeedback feedback) =>
      switch (feedback.actions.firstOrNull?.action) {
        CommandAction(
          command: ControlCommand.instrumentNext ||
              ControlCommand.instrumentPrevious,
        ) =>
          true,
        _ => false,
      };

  void _show(ExternalFeedback feedback) {
    if (_notices.isClosed) return;
    final names = _trackNames();
    final multiTarget = feedback.targetCount > 1;
    final hasBody = feedback.actions.isEmpty && !multiTarget;
    ({String title, String? body, List<ExternalFeedbackRow> rows}) text(
      AppLocalizations l10n,
    ) => externalFeedbackText(
      l10n,
      names,
      _rig(),
      feedback,
      fadeUnit: _fadeUnit(),
    );
    // A press says its action alone; every changed target is a row.
    final tracks = feedback.actions.isNotEmpty && !multiTarget
        ? const <int?>[]
        : externalFeedbackTracks(feedback);
    _notices.show(
      Notice(
        id: !multiTarget && _changesInstrument(feedback)
            ? AppNoticeId.externalInstrument
            : AppNoticeId.externalControl,
        tone: NoticeTone.success,
        brief: true,
        title: (l10n) => text(l10n).title,
        body: hasBody ? (l10n) => text(l10n).body! : null,
        detailRows: tracks.isEmpty
            ? null
            : [
                for (final (index, channel) in tracks.indexed)
                  NoticeDetailRow(
                    label: (l10n) => text(l10n).rows[index].label,
                    value: (l10n) => text(l10n).rows[index].value,
                    channel: channel,
                    short: (l10n) => text(l10n).rows[index].short!,
                  ),
              ],
      ),
    );
    _timer?.cancel();
    _timer = Timer(interval, _flush);
  }

  /// Stops listening.
  Future<void> close() {
    _timer?.cancel();
    return _subscription.cancel();
  }
}
