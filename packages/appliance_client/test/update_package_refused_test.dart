import 'package:appliance_client/appliance_client.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:test/test.dart';

void main() {
  test('a package refusal names itself', () {
    expect(
      const UpdatePackageRefused(UpdatePackageRefusal.unverified).toString(),
      'UpdatePackageRefused(unverified)',
    );
    expect(
      UpdatePackageRefused(
        UpdatePackageRefusal.notNewer,
        version: Version(0, 9, 0),
      ).toString(),
      'UpdatePackageRefused(notNewer, 0.9.0)',
    );
  });
}
