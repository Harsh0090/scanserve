import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/utils/page_permissions.dart';

void main() {
  const owner = {'role': 'owner'};
  const full = {'role': 'manager', 'permissionLevel': 'FULL'};
  const limited = {'role': 'manager', 'permissionLevel': 'LIMITED'};

  test('owner and superadmin open everything', () {
    for (final u in [owner, {'role': 'superadmin'}]) {
      expect(canOpenDashboardPage(u, '/dashboard/settings'), isTrue);
      expect(canOpenDashboardPage(u, '/dashboard/salary-payroll'), isTrue);
    }
  });

  test('not loaded yet → allowed (login checks elsewhere)', () {
    expect(canOpenDashboardPage(null, '/dashboard/settings'), isTrue);
  });

  test('full manager: website standard list', () {
    expect(canOpenDashboardPage(full, '/dashboard/analytics'), isTrue);
    expect(canOpenDashboardPage(full, '/dashboard/tablegenerator'), isTrue);
    expect(canOpenDashboardPage(full, '/dashboard/settings'), isFalse);
    expect(canOpenDashboardPage(full, '/dashboard/item-sales'), isFalse);
    expect(canOpenDashboardPage(full, '/dashboard/createmanager'), isFalse);
  });

  test('limited manager: operations only', () {
    expect(canOpenDashboardPage(limited, '/dashboard/orders'), isTrue);
    expect(canOpenDashboardPage(limited, '/dashboard/inventory'), isTrue);
    expect(canOpenDashboardPage(limited, '/dashboard/analytics'), isFalse);
    expect(canOpenDashboardPage(limited, '/dashboard/tablegenerator'), isFalse);
  });

  test('owner-only pages blocked for any manager', () {
    expect(canOpenDashboardPage(full, '/dashboard/salary-payroll'), isFalse);
    expect(canOpenDashboardPage(full, '/dashboard/attendance/2026-12'), isFalse);
  });

  test('pages outside the menu stay open (profile, pos)', () {
    expect(canOpenDashboardPage(limited, '/dashboard/profile'), isTrue);
    expect(canOpenDashboardPage(limited, '/dashboard/pos'), isTrue);
  });

  test('food truck / games extras', () {
    expect(canOpenDashboardPage(limited, '/dashboard/payment-setup'), isFalse);
    expect(
        canOpenDashboardPage(
            {...limited, 'businessType': 'FOOD_TRUCK', 'hasGames': true}, '/dashboard/payment-setup'),
        isTrue);
    expect(canOpenDashboardPage({...full, 'hasGames': true}, '/dashboard/games'), isTrue);
  });

  test('page names and account types', () {
    expect(dashboardPageName('/dashboard/analytics'), 'Analytics');
    expect(dashboardPageName('/dashboard/salary-payroll'), 'Salary & Payroll');
    expect(dashboardPageName('/dashboard/unknown'), 'this page');
    expect(dashboardAccountType(full), 'Full access manager');
    expect(dashboardAccountType(limited), 'Operations only staff member');
  });
}
