import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/app/backup_notices.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:storage_repository/storage_repository.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  group('BackupNotices (SEG-230)', () {
    late StreamController<DriveExportProgress> exports;
    late NoticesCubit notices;
    late BackupNotices presenter;

    setUp(() {
      exports = StreamController<DriveExportProgress>(sync: true);
      notices = NoticesCubit();
      presenter = BackupNotices(exports: exports.stream, notices: notices);
    });

    tearDown(() async {
      await presenter.close();
      await exports.close();
      await notices.close();
    });

    DriveExportProgress progress(
      double fraction, {
      WritePurpose purpose = WritePurpose.backup,
      bool ended = false,
    }) => DriveExportProgress(
      title: 'Evening loop',
      purpose: purpose,
      fraction: fraction,
      ended: ended,
    );

    test('a backup stands in the band with its share copied', () {
      exports.add(progress(0.62));
      final notice = notices.state.banner!.notice;
      expect(notice.id, AppNoticeId.backup);
      expect(notice.tone, NoticeTone.neutral);
      expect(notice.icon, NoticeIcon.usb);
      expect(notice.title(l10n), 'Backing up Evening loop');
      expect(notice.progress, 0.62);
      expect(notice.body!(l10n), '62%');
    });

    test('it goes when the copy ends, however it ends', () {
      exports
        ..add(progress(0.4))
        ..add(progress(0.4, ended: true));
      expect(notices.state.banner, isNull);
    });

    test('two backups: the band stands until the last one ends', () {
      exports
        ..add(progress(0.4))
        ..add(
          const DriveExportProgress(
            title: 'Night set',
            purpose: WritePurpose.backup,
            fraction: 0.1,
          ),
        )
        ..add(progress(1, ended: true));
      final notice = notices.state.banner!.notice;
      expect(notice.title(l10n), 'Backing up Night set');
      expect(notice.progress, 0.1);
      exports.add(
        const DriveExportProgress(
          title: 'Night set',
          purpose: WritePurpose.backup,
          fraction: 1,
          ended: true,
        ),
      );
      expect(notices.state.banner, isNull);
    });

    test('an export that is not a backup says nothing', () {
      exports.add(progress(0.5, purpose: WritePurpose.copy));
      expect(notices.state.banner, isNull);
    });
  });
}
