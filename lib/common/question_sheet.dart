import 'package:material_ui/material_ui.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Asks [title] on a [QuestionSheet] with Cancel and one answer,
/// [confirmLabel]; true when the player goes through with it. The answer is
/// red when it deletes something ([destructive]), else white.
///
/// [overStage] places it over the stage rather than over a page.
Future<bool> showConfirmSheet(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
  bool destructive = false,
  bool overStage = false,
  Key? sheetKey,
}) async {
  final confirmed = await showSystemSheet<bool>(
    context,
    overStage: overStage,
    builder: (context) => QuestionSheet(
      key: sheetKey,
      title: title,
      body: body,
      cancelKey: const Key('console_confirm_cancel'),
      answers: [
        SystemButton(
          key: const Key('console_confirm_confirm'),
          label: confirmLabel,
          primary: !destructive,
          destructive: destructive,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// A sheet that asks one question: its [title], the thing it is about
/// ([name]) when the title does not say, a sentence ([body]), and at the
/// foot Cancel at the start and the [answers] at the end.
///
/// Cancel closes the sheet with null unless [onCancel] says otherwise, and
/// the encoder starts on it.
class QuestionSheet extends StatelessWidget {
  /// Creates a [QuestionSheet].
  const new({
    required this.title,
    required this.answers,
    this.name,
    this.body,
    this.cancelKey,
    this.onCancel,
    super.key,
  });

  /// The question.
  final String title;

  /// The thing it is about, on its own line with a dot.
  final String? name;

  /// What the answers do.
  final String? body;

  /// The answers, the likeliest last.
  final List<SystemButton> answers;

  /// Cancel's key.
  final Key? cancelKey;

  /// What Cancel does; null closes the sheet.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) => SystemSheet(
    width: 1100,
    title: title,
    actions: [
      SystemButton(
        key: cancelKey,
        label: context.l10n.cancel,
        autofocus: true,
        onPressed: onCancel ?? () => Navigator.of(context).pop(),
      ),
      const Spacer(),
      ...answers,
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 28,
      children: [
        if (name case final name?) SheetNameRow(name),
        if (body case final body?)
          AppText(
            body,
            style: name == null
                ? TextStyle(
                    color: context.stagePalette.ink,
                    fontSize: 28,
                    height: 1.4,
                  )
                : TextStyle(
                    color: context.stagePalette.muted,
                    fontSize: 24,
                    height: 1.4,
                  ),
          ),
      ],
    ),
  );
}

/// One thing a sheet is about: a dot and its name, cut at the sheet's edge.
class SheetNameRow extends StatelessWidget {
  /// Creates a [SheetNameRow].
  const new(this.name, {super.key});

  /// The name.
  final String name;

  /// The name's look.
  static TextStyle style(BuildContext context) => TextStyle(
    color: context.stagePalette.ink,
    fontSize: 26,
    fontWeight: FontWeight.w700,
    height: 1.2,
  );

  @override
  Widget build(BuildContext context) => Row(
    spacing: 14,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(
          color: context.stagePalette.muted,
          shape: BoxShape.circle,
        ),
        child: const SizedBox.square(dimension: 10),
      ),
      Expanded(
        child: AppText(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style(context),
        ),
      ),
    ],
  );
}
