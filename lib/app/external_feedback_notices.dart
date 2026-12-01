import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/model/external_feedback.dart';
import 'package:segno/control/view/external_feedback_text.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';

/// Says in the top bar what each external control did (SEG-116): a brief
/// confirmation, which the readout's band repeats.
///
/// One id for every external control, so the newest replaces the last in
/// place: a moving pedal's value stays up while it moves. The countdown
/// waits [Notice.settle] after the last change, then runs for
/// [Notice.duration]. A moving expression pedal reports many times a second;
/// its message changes at most once an [interval], always ending on the
/// newest value, and each change starts that wait again. A press is said
/// at once.
class ExternalFeedbackNotices {
  /// Starts saying what [feedback] reports, in the notice centre.
  ///
  /// The track names are read when a message goes up. The name callbacks
  /// resolve an effect the way the control catalogue does.
  new({
    required Stream<ExternalFeedback> feedback,
    required this._notices,
    required this._trackNames,
    required this._activationName,
    required this._valueTargetName,
    required this._valueRowName,
    this.interval = const Duration(milliseconds: 100),
  }) {
    _subscription = feedback.listen(_onFeedback);
  }

  /// The shortest time between two changes of the message.
  final Duration interval;

  final NoticesCubit _notices;
  final List<String> Function() _trackNames;
  final String Function(AppLocalizations l10n, FxBindingTarget target)
  _activationName;
  final ({String destination, String group, String control}) Function(
    AppLocalizations l10n,
    List<String> trackNames,
    ControlValueTarget target,
  )
  _valueTargetName;
  final String Function(
    AppLocalizations l10n,
    List<String> trackNames,
    ControlValueTarget target,
  )
  _valueRowName;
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

  void _show(ExternalFeedback feedback) {
    if (_notices.isClosed) return;
    final names = _trackNames();
    final multiTarget = feedback.targetCount > 1;
    final hasBody = feedback.actions.isEmpty && !multiTarget;
    ({String title, String? body, List<({String label, String value})> rows})
    text(AppLocalizations l10n) => externalFeedbackText(
      l10n,
      names,
      feedback,
      activationName: (target) => _activationName(l10n, target),
      valuePlace: (target) => _valueTargetName(l10n, names, target).destination,
      valueRow: (target) => _valueRowName(l10n, names, target),
    );
    final detailRows = multiTarget
        ? [
            for (var index = 0; index < feedback.targetCount; index++)
              NoticeDetailRow(
                label: (l10n) => text(l10n).rows[index].label,
                value: (l10n) => text(l10n).rows[index].value,
              ),
          ]
        : null;
    _notices.show(
      Notice(
        id: AppNoticeId.externalControl,
        tone: NoticeTone.success,
        brief: true,
        title: (l10n) => text(l10n).title,
        body: hasBody ? (l10n) => text(l10n).body! : null,
        icon: multiTarget ? LucideIcons.layers2 : null,
        detailRows: detailRows,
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
