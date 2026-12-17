import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/app/dashboard/superadmin/page.dart';

void main() {
  test('IST date rolls over at 18:30 UTC', () {
    expect(superAdminIstDate(0, DateTime.utc(2026, 12, 16, 18, 29)), '2026-12-16');
    expect(superAdminIstDate(0, DateTime.utc(2026, 12, 16, 18, 30)), '2026-12-17');
    expect(superAdminIstDate(1, DateTime.utc(2026, 12, 16, 18, 30)), '2026-12-16');
  });

  test('query per mode', () {
    final now = DateTime.utc(2026, 12, 17, 6);
    expect(superAdminQuery('today', '', '', now), '');
    expect(superAdminQuery('yesterday', '', '', now), '?from=2026-12-16&to=2026-12-16');
    expect(superAdminQuery('custom', '', '', now), isNull);
    expect(superAdminQuery('custom', '2026-12-01', '', now), '?from=2026-12-01&to=2026-12-01');
    expect(superAdminQuery('custom', '2026-12-01', '2026-12-05', now), '?from=2026-12-01&to=2026-12-05');
  });
}
