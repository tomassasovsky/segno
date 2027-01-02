import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_tap.dart';
import 'package:material_ui/material_ui.dart';

/// A value between a button that makes it less and one that makes it more.
class CompanionStepper extends StatelessWidget {
  /// Creates a [CompanionStepper].
  const new({
    required this.value,
    required this.lessLabel,
    required this.moreLabel,
    required this.onLess,
    required this.onMore,
    this.caption,
    this.onValue,
    this.valueLabel,
    this.isOff = false,
    super.key,
  });

  /// The value, as it is written.
  final String value;

  /// Under the value, such as “Tap” under a tempo.
  final String? caption;

  /// What a screen reader says for the minus.
  final String lessLabel;

  /// What a screen reader says for the plus.
  final String moreLabel;

  /// One step down. Null at the lowest value.
  final VoidCallback? onLess;

  /// One step up. Null at the highest value.
  final VoidCallback? onMore;

  /// What a tap on the value does. Null when it does nothing.
  final VoidCallback? onValue;

  /// What a screen reader says for the value, when a tap on it does something.
  final String? valueLabel;

  /// Whether the value counts for nothing now, which dims all of it. Its
  /// buttons then do nothing.
  final bool isOff;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: isOff ? .4 : 1,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _StepButton(
          sign: '−',
          label: lessLabel,
          onTap: isOff ? null : onLess,
          disabledOpacity: isOff ? 1 : .38,
        ),
        Flexible(
          child: onValue == null
              ? _Value(value: value, caption: caption)
              : CompanionTap(
                  onTap: onValue,
                  label: valueLabel,
                  radius: context.scale(14),
                  child: _Value(value: value, caption: caption),
                ),
        ),
        _StepButton(
          sign: '+',
          label: moreLabel,
          onTap: isOff ? null : onMore,
          disabledOpacity: isOff ? 1 : .38,
        ),
      ],
    ),
  );
}

class const _Value({
  required final String value,
  required final String? caption,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final caption = this.caption;
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: scale(caption == null ? 54 : 66)),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value,
              style: context.type.stepped.copyWith(
                color: caption == null ? colors.label : colors.sub,
                fontSize: caption == null ? null : scale(20),
                height: caption == null ? null : 1.05,
              ),
            ),
            if (caption != null)
              Text(
                caption,
                style: context.type.caption.copyWith(
                  color: colors.dim,
                  fontWeight: FontWeight.w600,
                  height: 1.15,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class const _StepButton({
  required final String sign,
  required final String label,
  required final VoidCallback? onTap,
  required final double disabledOpacity,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final size = context.isWide ? const Size(44, 52) : const Size(46, 48);
    return CompanionTap(
      onTap: onTap,
      label: label,
      radius: context.spacing.pill,
      disabledOpacity: disabledOpacity,
      minSize: Size(scale(size.width), scale(size.height)),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        // A sign, not a word: it is as large as the button lets it be.
        child: Text(
          sign,
          textScaler: TextScaler.noScaling,
          style: context.type.step.copyWith(color: context.colors.sub),
        ),
      ),
    );
  }
}
