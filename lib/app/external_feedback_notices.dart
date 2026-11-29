import 'dart:async';

import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/external_feedback_text.dart';
import 'package:segno/notices/notices.dart';

/// Says in the top bar what each external control did (SEG-116): a brief
/// confirmation, which the readout's band repeats.
///
/// One id for every external control, so the newest replaces the last in
/// place and its time restarts: a moving pedal's value stays up while it
/// moves and goes [Notice.duration] after it stops. A moving expression
/// pedal reports many times a second; its message changes at most once an
/// [interval], always ending on the newest value. A press is said at once.
class ExternalFeedbackNotices {
  /// Starts saying what [feedback] reports, in the notice centre.
  ///
  /// The track names are read when a message goes up; the looper names an
  /// effect's parameters.
  new({
    required Stream<ExternalFeedback> feedback,
    required this._notices,
    required this._trackNames,
    required this._looper,
    this.interval = const Duration(milliseconds: 100),
  }) {
    _subscription = feedback.listen(_onFeedback);
  }

  /// The shortest time between two changes of the message.
  final Duration interval;

  final NoticesCubit _notices;
  final List<String> Function() _trackNames;
  final LooperRepository _looper;
  late final StreamSubscription<ExternalFeedback> _subscription;
  Timer? _timer;
  ExternalFeedback? _pending;

  void _onFeedback(ExternalFeedback feedback) {
    if (feedback is ExternalControlsSet && (_timer?.isActive ?? false)) {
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

  void _show(ExternalFeedback feedback) {
    if (_notices.isClosed) return;
    final names = _trackNames();
    _notices.show(
      Notice(
        id: AppNoticeId.externalControl,
        tone: NoticeTone.success,
        brief: true,
        title: (l10n) =>
            externalFeedbackText(l10n, names, _looper, feedback).title,
        body: feedback is ExternalActionDone
            ? null
            : (l10n) =>
                  externalFeedbackText(l10n, names, _looper, feedback).body!,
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
