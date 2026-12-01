import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/cubit/notices_cubit.dart';
import 'package:segno/notices/model/notice.dart';

/// The app's notices, whose words take the app's localizations.
///
/// The model and the notice centre are written over the localizations type
/// so that neither imports it; these names bind it, and the rest of the app
/// uses them.
typedef NoticeText = NoticeTextOf<AppLocalizations>;

/// A notice's one action, worded with the app's localizations.
typedef NoticeAction = NoticeActionOf<AppLocalizations>;

/// One row of a brief notice's detail card, worded with the app's
/// localizations.
typedef NoticeDetailRow = NoticeDetailRowOf<AppLocalizations>;

/// One message, worded with the app's localizations.
typedef Notice = NoticeOf<AppLocalizations>;

/// A notice as it is on screen.
typedef ShownNotice = ShownNoticeOf<AppLocalizations>;

/// Everything the notice surfaces draw.
typedef NoticesState = NoticesStateOf<AppLocalizations>;

/// The app's one notice centre.
typedef NoticesCubit = NoticesCubitOf<AppLocalizations>;
