// Which dashboard pages a logged-in user may OPEN (also when navigating to the
// route directly) — port of the website's utils/pagePermissions.js
// (2026-12-08). Same rules as the sidebar: owner = everything; managers =
// only their menu items. Paths are the APP's routes (e.g. the website's
// /dashboard/payment is /dashboard/payment-setup here).

class DashboardPage {
  final String name;
  final String href;
  const DashboardPage(this.name, this.href);
}

/// Page address → menu name (same names as the sidebar).
const List<DashboardPage> dashboardPages = [
  DashboardPage('Live Orders', '/dashboard/orders'),
  DashboardPage('Table Management', '/dashboard/OwnerSetup'),
  DashboardPage('Analytics', '/dashboard/analytics'),
  DashboardPage('Expense Tracker', '/dashboard/profit'),
  DashboardPage('Upsell Logic', '/dashboard/upsell'),
  DashboardPage('Item Sales', '/dashboard/item-sales'),
  DashboardPage('Menu Manager', '/dashboard/menu'),
  DashboardPage('Offers', '/dashboard/offers'),
  DashboardPage('Inventory', '/dashboard/inventory'),
  DashboardPage('Games', '/dashboard/games'),
  DashboardPage('Payment Setup', '/dashboard/payment-setup'),
  DashboardPage('Settings', '/dashboard/settings'),
  DashboardPage('QR Print', '/dashboard/tablegenerator'),
  DashboardPage('Staff Manager', '/dashboard/createmanager'),
  DashboardPage('Branch Control', '/dashboard/createbranch'),
  DashboardPage('Buy Subscription', '/dashboard/IncreaseBranchLimit'),
];

/// Owner-only pages that are not (or no longer) in the manager menu.
const Map<String, String> ownerOnlyPages = {
  '/dashboard/salary-payroll': 'Salary & Payroll',
  '/dashboard/attendance': 'Attendance',
  '/dashboard/manageplan': 'Plan',
  '/dashboard/superadmin': 'Super Admin',
};

bool _under(String path, String href) => path == href || path.startsWith('$href/');

/// Menu names a non-owner may use (website Sidebar.js non-owner lists).
List<String> allowedDashboardPageNames(Map? user) {
  final limited = ['Live Orders', 'Table Management', 'Expense Tracker', 'Menu Manager', 'Inventory'];
  final standard = [
    'Live Orders', 'Table Management', 'Analytics', 'Expense Tracker',
    'Menu Manager', 'QR Print', 'Inventory',
  ];
  if ('${user?['businessType'] ?? ''}'.toUpperCase() == 'FOOD_TRUCK') {
    limited.add('Payment Setup');
    standard.add('Payment Setup');
  }
  if (user?['hasGames'] == true) {
    limited.add('Games');
    standard.add('Games');
  }
  return user?['permissionLevel'] == 'LIMITED' ? limited : standard;
}

bool _isOwnerLike(Map user) {
  final role = '${user['role'] ?? ''}';
  return role == 'owner' || role == 'superadmin';
}

/// Friendly page name for the "No access" message (e.g. "Analytics").
String dashboardPageName(String path) {
  for (final e in ownerOnlyPages.entries) {
    if (_under(path, e.key)) return e.value;
  }
  for (final p in dashboardPages) {
    if (_under(path, p.href)) return p.name;
  }
  return 'this page';
}

bool canOpenDashboardPage(Map? user, String? path) {
  // not loaded yet: login checks happen elsewhere
  if (user == null || path == null || path.isEmpty) return true;
  if (_isOwnerLike(user)) return true;
  if (ownerOnlyPages.keys.any((href) => _under(path, href))) return false;
  DashboardPage? page;
  for (final p in dashboardPages) {
    if (_under(path, p.href)) {
      page = p;
      break;
    }
  }
  if (page == null) return true; // pages not in the menu (e.g. profile): unchanged
  return allowedDashboardPageNames(user).contains(page.name);
}

/// "Full access manager" / "Operations only staff member" / "staff member".
String dashboardAccountType(Map? user) {
  if (user?['role'] == 'manager') {
    return user?['permissionLevel'] == 'FULL'
        ? 'Full access manager'
        : 'Operations only staff member';
  }
  return 'staff member';
}
