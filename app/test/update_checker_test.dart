import 'package:diallad_app/src/state/update_checker.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('UpdateChecker normalizes and compares semver strings', () {
    expect(UpdateChecker.normalizeVersion('v1.2.3+4'), '1.2.3');
    expect(UpdateChecker.normalizeVersion('V0.9.0-beta'), '0.9.0');
    expect(UpdateChecker.compareVersions('1.0.0', '1.0.1'), lessThan(0));
    expect(UpdateChecker.compareVersions('1.0.0', '1.1.0'), lessThan(0));
    expect(UpdateChecker.compareVersions('1.0.0', '2.0.0'), lessThan(0));
    expect(UpdateChecker.compareVersions('1.0.0', 'v1.0.0'), 0);
    expect(UpdateChecker.compareVersions('1.2.0', '1.1.9'), greaterThan(0));
  });
}
