/// Keeps what is said about a delivered take until the band's `SAVING` pill
/// has filled and gone (SEG-242): beside the pill the message has no room.
///
/// The stage and `PerformanceAutoStopNotice` hand it their notices and
/// `StageRecTimer` says while the pill is there. With no pill, or no stage,
/// a notice shows at once.
class SavedNoticeHold {
  bool _pill = false;
  void Function()? _held;

  /// Says whether the pill is there; once it is not, a held notice shows.
  void setPill({required bool shown}) {
    _pill = shown;
    if (!shown) flush();
  }

  /// Runs [notice] now, or when the pill has gone.
  void show(void Function() notice) => _pill ? _held = notice : notice();

  /// Shows a held notice now, ahead of one that must not wait.
  void flush() {
    final held = _held;
    _held = null;
    held?.call();
  }
}
