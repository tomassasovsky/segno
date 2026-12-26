import 'package:companion/takes/takes.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

import '../../helpers/helpers.dart';

void main() {
  group(DownloadCubit, () {
    test('starts without a download', () async {
      final repositories = TestRepositories();
      final cubit = DownloadCubit(
        console: repositories.console,
        takes: repositories.takes,
      );
      addTearDown(cubit.close);

      const download = TakeDownload(
        takeId: 'take-1',
        files: TakeFiles.mix,
        bytes: 0,
        total: 1024,
      );
      expect(cubit.state, const DownloadState());
      expect(cubit.state, isNot(const DownloadState(download: download)));
    });
  });
}
