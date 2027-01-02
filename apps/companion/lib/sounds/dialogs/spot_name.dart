import 'dart:async';
import 'dart:math' as math;

import 'package:companion/common/titled_row.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/cubit/spot_settings_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// What an input, a track or an output is called. For an input, what is
/// [plugged] in is a name to choose: Segno reads it from there.
class const SpotName({
  required final String name,

  /// Null for a track and an output.
  required final InputSource? plugged,
  super.key,
}) extends StatefulWidget {
  @override
  State<SpotName> createState() => _SpotNameState();
}

/// What can be plugged in, as the player chooses it.
enum _Plugged { guitar, mic, keys, drums, other }

class _SpotNameState extends State<SpotName> {
  /// What fits on a tile.
  static const int _length = 18;

  late final SpotSettingsCubit _cubit;
  final TextEditingController _text = TextEditingController();
  late final FocusNode _focus = FocusNode()..addListener(_onFocus);

  /// Whether the player writes what else is plugged in.
  bool _isOther = false;

  /// The name that the console was asked for, until it says one.
  String? _asked;

  /// The name that was put into the field. Another one is the player's.
  late String _given;

  @override
  void initState() {
    super.initState();
    _cubit = context.read<SpotSettingsCubit>();
    _give(widget.name);
  }

  /// The name that the player wrote, or null when there is nothing to change.
  String? get _written {
    final name = _text.text.trim();
    return name.isEmpty || name == _given ? null : name;
  }

  void _give(String name) => _text.text = _given = name;

  void _onFocus() {
    if (_focus.hasFocus) return;
    _save();
    if (mounted) setState(() => _isOther = false);
  }

  /// Gives it the name in the field. Without one, it keeps what it had.
  void _save() {
    if (_written case final name?) {
      unawaited(_rename(name));
    } else {
      _give(_asked ?? widget.name);
    }
  }

  Future<void> _rename(String name) {
    _asked = name;
    _give(name);
    return _cubit.rename(
      name,
      onRefused: () {
        if (_asked == name) _asked = null;
        if (mounted && !_focus.hasFocus) _give(_asked ?? widget.name);
      },
    );
  }

  void _plug(_Plugged plugged, String name) {
    if (plugged != _Plugged.other) {
      unawaited(_rename(name));
      return;
    }
    setState(() => _isOther = true);
    _text.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _text.text.length,
    );
    _focus.requestFocus();
  }

  @override
  void didUpdateWidget(SpotName oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Somebody named it on the console, or this did.
    if (widget.name == oldWidget.name) return;
    _asked = null;
    if (!_focus.hasFocus) _give(widget.name);
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_onFocus)
      ..dispose();
    // The back gesture can close the dialog while the player writes.
    if (_written case final name?) unawaited(_cubit.rename(name));
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final choices = {
      _Plugged.guitar: l10n.morePluggedGuitar,
      _Plugged.mic: l10n.morePluggedMic,
      _Plugged.keys: l10n.morePluggedKeys,
      _Plugged.drums: l10n.morePluggedDrums,
      _Plugged.other: l10n.morePluggedOther,
    };
    final plugged = switch (widget.plugged) {
      // Nothing is plugged into one of the console's own instruments.
      null || InputSource.instrument => null,
      _ when _isOther => _Plugged.other,
      InputSource.guitar => _Plugged.guitar,
      InputSource.mic => _Plugged.mic,
      InputSource.keys || InputSource.synth => _Plugged.keys,
      InputSource.drum || InputSource.pads => _Plugged.drums,
      InputSource.unknown => _Plugged.other,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.scale(14),
      children: [
        if (plugged != null)
          TitledRow(
            title: l10n.morePlugged,
            child: CompanionChoices<_Plugged>(
              choices: choices,
              chosen: {plugged},
              onTap: (tapped) {
                // A name of the player's own stays.
                if (tapped == plugged && tapped != _Plugged.other) return;
                _plug(tapped, choices[tapped]!);
              },
            ),
          ),
        TitledRow(
          title: l10n.moreName,
          isGroup: false,
          child: CompanionField(
            controller: _text,
            focusNode: _focus,
            label: l10n.moreName,
            maxLength: math.max(_length, widget.name.length),
            onTapOutside: _focus.unfocus,
          ),
        ),
      ],
    );
  }
}
