import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/instruments/view/editor_sections.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// The drawing beside a tab's tiles (InstrMain's filter, InstrEnv's
/// envelope): what [roles] set, drawn from what the sound plays, its points
/// dragged to change them.
class EditorPictureView extends StatefulWidget {
  /// Creates an [EditorPictureView].
  const new({
    required this.picture,
    required this.roles,
    required this.section,
    required this.caption,
    required this.state,
    super.key,
  });

  /// What it draws.
  final EditorPicture picture;

  /// The controls it draws, by role.
  final Map<EditorRole, EditorControl> roles;

  /// The row label key of their section.
  final String section;

  /// The words over it.
  final String caption;

  /// What the sound plays.
  final DeviceEditorState state;

  /// The drawing's width.
  static const double width = 520;

  @override
  State<EditorPictureView> createState() => _EditorPictureViewState();
}

/// The envelope's points, by role.
const Map<EditorRole, String> _handles = {
  EditorRole.attack: 'A',
  EditorRole.decay: 'D',
  EditorRole.sustain: 'S',
  EditorRole.release: 'R',
};

class _EditorPictureViewState extends State<EditorPictureView> {
  /// The point being dragged.
  EditorRole? _dragging;

  /// Where each control dragged stands, 0..1.
  final _at = <EditorRole, double>{};

  AbletonParameter? _parameterOf(EditorRole role) =>
      switch (widget.roles[role]) {
        final control? => widget.state.parameter(control.parameter),
        null => null,
      };

  double _position(EditorRole role) {
    final control = widget.roles[role];
    final parameter = _parameterOf(role);
    if (control == null || parameter == null) return 0;
    return editorPosition(
      control,
      widget.state.valueOf(parameter),
      min: parameter.min,
      max: parameter.max,
    );
  }

  double _valueAt(EditorRole role, double position) {
    final parameter = _parameterOf(role)!;
    return editorValueAt(
      widget.roles[role]!,
      position,
      min: parameter.min,
      max: parameter.max,
    );
  }

  void _point(EditorRole role) {
    final control = widget.roles[role];
    final parameter = _parameterOf(role);
    if (control == null || parameter == null) return;
    final l10n = context.l10n;
    // The page takes focus, so the encoder's push resets this point.
    EditorEncoderScope.read(context)
      ..focus.requestFocus()
      ..point(
        editorTargetOf(
          context,
          control: control,
          parameter: parameter,
          section: widget.section,
          hint: widget.picture == EditorPicture.filter
              ? l10n.deviceEditorDragPointHint
              : l10n.deviceEditorDragHint(_handles[role]!),
        ),
      );
  }

  _Geometry _geometry(Size size) => _Geometry(size, {
    for (final role in widget.roles.keys) role: _position(role),
  });

  void _start(DragStartDetails details) {
    final g = _geometry(context.size!);
    final role = switch (widget.picture) {
      EditorPicture.filter => EditorRole.cutoff,
      EditorPicture.envelope => g.nearest(details.localPosition),
    };
    if (role == null) return;
    _dragging = role;
    _at
      ..clear()
      ..addAll({for (final role in widget.roles.keys) role: _position(role)});
    _point(role);
  }

  void _update(DragUpdateDetails details) {
    final role = _dragging;
    if (role == null) return;
    final g = _geometry(context.size!);
    final p = details.localPosition;
    final cubit = context.read<DeviceEditorCubit>();
    final moved = <EditorRole, double>{};
    switch (widget.picture) {
      case EditorPicture.filter:
        moved[EditorRole.cutoff] = g.cutoffAt(p.dx);
        if (widget.roles.containsKey(EditorRole.resonance)) {
          moved[EditorRole.resonance] = g.resonanceAt(p.dy);
        }
      case EditorPicture.envelope:
        moved[role] = g.envelopeAt(role, p);
    }
    _at.addAll(moved);
    cubit.moveAll({
      for (final MapEntry(key: role, value: at) in moved.entries)
        widget.roles[role]!.parameter: _valueAt(role, at),
    }, moving: widget.roles[role]!.parameter);
  }

  void _end(DragEndDetails details) {
    final role = _dragging;
    if (role == null) return;
    _dragging = null;
    final dragged = switch (widget.picture) {
      EditorPicture.filter => [
        EditorRole.cutoff,
        if (widget.roles.containsKey(EditorRole.resonance))
          EditorRole.resonance,
      ],
      EditorPicture.envelope => [role],
    };
    unawaited(
      context.read<DeviceEditorCubit>().commitAll({
        for (final role in dragged)
          widget.roles[role]!.parameter: _valueAt(role, _at[role]!),
      }, moving: widget.roles[role]!.parameter),
    );
  }

  @override
  Widget build(BuildContext context) {
    final focused = EditorEncoderScope.of(context).value?.id;
    final focusedRole = [
      for (final MapEntry(key: role, value: control) in widget.roles.entries)
        if (control.parameter == focused) role,
    ].firstOrNull;
    final cutoff = widget.roles[EditorRole.cutoff];
    final cutoffParameter = _parameterOf(EditorRole.cutoff);
    return Container(
      width: EditorPictureView.width,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: context.stagePalette.detail,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.stagePalette.detailEdge, width: 2),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const Key('editor_picture'),
              behavior: HitTestBehavior.opaque,
              onPanStart: _start,
              onPanUpdate: _update,
              onPanEnd: _end,
              onPanCancel: () {
                _dragging = null;
                context.read<DeviceEditorCubit>().cancel();
              },
              child: CustomPaint(
                painter: _PicturePainter(
                  picture: widget.picture,
                  positions: {
                    for (final role in widget.roles.keys) role: _position(role),
                  },
                  focused: focusedRole,
                  low: cutoff == null || cutoffParameter == null
                      ? ''
                      : cutoff.readout(cutoffParameter.min),
                  high: cutoff == null || cutoffParameter == null
                      ? ''
                      : cutoff.readout(cutoffParameter.max),
                  stagePalette: context.stagePalette,
                ),
              ),
            ),
          ),
          Positioned(
            left: 20,
            top: 16,
            child: IgnorePointer(child: EditorCaption(widget.caption)),
          ),
        ],
      ),
    );
  }
}

/// Where a drawing's parts sit in a box of [size], the board's 516 × 388
/// drawing stretched to it.
class _Geometry {
  const new(this.size, this.positions);

  final Size size;
  final Map<EditorRole, double> positions;

  double get _sx => size.width / 516;
  double get _sy => size.height / 388;

  // The filter.
  double get fx0 => 30 * _sx;
  double get fx1 => 486 * _sx;
  double get base => 190 * _sy;
  double get peak => 90 * _sy;

  double cutoffAt(double x) => ((x - fx0) / (fx1 - fx0)).clamp(0.0, 1.0);
  double resonanceAt(double y) => ((base - y) / peak).clamp(0.0, 1.0);

  // The envelope: each time takes up to 26% of the width, the sustain 22%.
  double get ex0 => 40 * _sx;
  double get ey0 => 340 * _sy;
  double get ew => 436 * _sx;
  double get eh => 260 * _sy;
  double get _span => 0.26 * ew;
  double _p(EditorRole role, double otherwise) => positions[role] ?? otherwise;
  double get xa => ex0 + _p(EditorRole.attack, 0) * _span;
  double get xd => xa + _p(EditorRole.decay, 0) * _span;
  double get ys => ey0 - _p(EditorRole.sustain, 0.6) * eh;
  double get xs => xd + 0.22 * ew;
  double get xr => xs + _p(EditorRole.release, 0) * _span;

  Map<EditorRole, Offset> get handles => {
    EditorRole.attack: Offset(xa, ey0 - eh),
    if (positions.containsKey(EditorRole.decay))
      EditorRole.decay: Offset(xd, ys),
    if (positions.containsKey(EditorRole.sustain))
      EditorRole.sustain: Offset((xd + xs) / 2, ys),
    EditorRole.release: Offset(xr, ey0),
  };

  EditorRole? nearest(Offset p) {
    EditorRole? best;
    var distance = 90.0;
    for (final MapEntry(key: role, value: at) in handles.entries) {
      final d = (at - p).distance;
      if (d < distance) {
        distance = d;
        best = role;
      }
    }
    return best;
  }

  double envelopeAt(EditorRole role, Offset p) => switch (role) {
    EditorRole.attack => (p.dx - ex0) / _span,
    EditorRole.decay => (p.dx - xa) / _span,
    EditorRole.sustain => (ey0 - p.dy) / eh,
    _ => (p.dx - xs) / _span,
  }.clamp(0.0, 1.0);
}

class _PicturePainter extends CustomPainter {
  const new({
    required this.picture,
    required this.positions,
    required this.focused,
    required this.low,
    required this.high,
    required this.stagePalette,
  });

  final StagePalette stagePalette;

  final EditorPicture picture;
  final Map<EditorRole, double> positions;
  final EditorRole? focused;
  final String low;
  final String high;

  @override
  void paint(Canvas canvas, Size size) {
    final g = _Geometry(size, positions);
    switch (picture) {
      case EditorPicture.filter:
        _filter(canvas, g);
      case EditorPicture.envelope:
        _envelope(canvas, g);
    }
  }

  void _filter(Canvas canvas, _Geometry g) {
    final rule = Paint()
      ..color = stagePalette.drawRule
      ..strokeWidth = 2;
    for (var x = g.fx0; x < g.fx1; x += 14) {
      canvas.drawLine(
        Offset(x, g.base),
        Offset(math.min(x + 6, g.fx1), g.base),
        rule,
      );
    }
    final cut = positions[EditorRole.cutoff] ?? 0;
    final res = positions[EditorRole.resonance] ?? 0;
    final path = Path();
    for (var i = 0; i <= 100; i++) {
      final f = i / 100;
      final d = f - cut;
      var y = g.base - res * g.peak * math.exp(-math.pow(d * 22, 2));
      if (d > 0) y += math.pow(d * 520, 1.15) * g.size.height / 388;
      y = math.min(y, 360 * g.size.height / 388);
      final x = g.fx0 + f * (g.fx1 - g.fx0);
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = stagePalette.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeJoin = StrokeJoin.round,
    );
    final point = Offset(g.fx0 + cut * (g.fx1 - g.fx0), g.base - res * g.peak);
    canvas
      ..drawCircle(point, 14, Paint()..color = stagePalette.focusFill)
      ..drawCircle(
        point,
        14,
        Paint()
          ..color = stagePalette.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4,
      );
    final y = 378 * g.size.height / 388;
    _text(canvas, low, Offset(g.fx0, y), stagePalette.faintText, 18);
    _text(
      canvas,
      high,
      Offset(g.fx1, y),
      stagePalette.faintText,
      18,
      end: true,
    );
  }

  void _envelope(Canvas canvas, _Geometry g) {
    canvas.drawLine(
      Offset(g.ex0, g.ey0),
      Offset(g.ex0 + g.ew, g.ey0),
      Paint()
        ..color = stagePalette.drawRule
        ..strokeWidth = 2,
    );
    final points = [
      Offset(g.ex0, g.ey0),
      Offset(g.xa, g.ey0 - g.eh),
      Offset(g.xd, g.ys),
      Offset(g.xs, g.ys),
      Offset(g.xr, g.ey0),
    ];
    final shape = Path()..addPolygon(points, false);
    canvas
      ..drawPath(
        Path()..addPolygon(points, true),
        Paint()..color = stagePalette.drawFill,
      )
      ..drawPath(
        shape,
        Paint()
          ..color = stagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeJoin = StrokeJoin.round,
      );
    for (final MapEntry(key: role, value: at) in g.handles.entries) {
      final on = role == focused;
      canvas
        ..drawCircle(
          at,
          on ? 14 : 10,
          Paint()..color = on ? stagePalette.accent : stagePalette.detail,
        )
        ..drawCircle(
          at,
          on ? 14 : 10,
          Paint()
            ..color = on ? stagePalette.accent : stagePalette.ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3,
        );
      _text(
        canvas,
        _handles[role]!,
        at - const Offset(0, 24),
        on ? stagePalette.accent : stagePalette.muted,
        20,
        centre: true,
      );
    }
  }

  /// [text] with its baseline at [at]: starting there, ending there when
  /// [end], or centred on it.
  void _text(
    Canvas canvas,
    String text,
    Offset at,
    Color color,
    double size, {
    bool end = false,
    bool centre = false,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          fontSize: size,
          fontWeight: centre ? FontWeight.w800 : FontWeight.w400,
          color: color,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final dx = centre
        ? at.dx - painter.width / 2
        : end
        ? at.dx - painter.width
        : at.dx;
    painter
      ..paint(
        canvas,
        Offset(
          dx,
          at.dy -
              painter.computeDistanceToActualBaseline(TextBaseline.alphabetic),
        ),
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_PicturePainter old) =>
      old.picture != picture ||
      old.focused != focused ||
      old.low != low ||
      old.high != high ||
      !_same(old.positions, positions) ||
      old.stagePalette != stagePalette;

  static bool _same(Map<EditorRole, double> a, Map<EditorRole, double> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);
}
