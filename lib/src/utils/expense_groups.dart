// Expense Tracker helpers — ports of the website's profit/page.js logic
// (2026-12): quick date filters on the LOCAL date (so "today" is right in
// India late at night, not UTC) and grouping same-type expenses.

/// Website quick filters, in display order.
const List<MapEntry<String, String>> expenseQuickFilters = [
  MapEntry('today', 'Today'),
  MapEntry('yesterday', 'Yesterday'),
  MapEntry('week', '7 Days'),
  MapEntry('month', 'This Month'),
  MapEntry('lastmonth', 'Last Month'),
];

/// `from` / `to` day (local, time 00:00) for a quick filter [key], or null
/// for an unknown key.
({DateTime from, DateTime to})? expenseQuickRange(String key, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  switch (key) {
    case 'today':
      return (from: today, to: today);
    case 'yesterday':
      final y = DateTime(today.year, today.month, today.day - 1);
      return (from: y, to: y);
    case 'week':
      return (from: DateTime(today.year, today.month, today.day - 6), to: today);
    case 'month':
      return (from: DateTime(today.year, today.month, 1), to: today);
    case 'lastmonth':
      return (
        from: DateTime(today.year, today.month - 1, 1),
        to: DateTime(today.year, today.month, 0), // last day of previous month
      );
  }
  return null;
}

class ExpenseGroup {
  final String key;
  final String label;
  final String category;
  num total = 0;
  final List<Map> items = [];
  ExpenseGroup(this.key, this.label, this.category);

  /// Label with underscores shown as spaces ("RAW_MATERIAL" → "RAW MATERIAL").
  String get niceName => label.replaceAll('_', ' ');
}

DateTime _dateOf(Map e) =>
    DateTime.tryParse('${e['expenseDate'] ?? ''}') ??
    DateTime.fromMillisecondsSinceEpoch(0);

num _amountOf(Map e) {
  final a = e['amount'];
  return a is num ? a : num.tryParse('$a') ?? 0;
}

/// Groups same-type expenses (OTHER is grouped by its title). Newest date
/// first inside a group; groups ordered by their newest entry.
List<ExpenseGroup> groupExpenses(List expenses) {
  final map = <String, ExpenseGroup>{};
  for (final e in expenses.whereType<Map>()) {
    final category = '${e['category'] ?? ''}';
    final isOther = category == 'OTHER';
    final title = '${e['title'] ?? ''}'.trim();
    final label = isOther && title.isNotEmpty ? title : category;
    final key = (isOther ? 'OTHER:' : '') + label.toLowerCase();
    final g = map.putIfAbsent(key, () => ExpenseGroup(key, label, category));
    g.total += _amountOf(e);
    g.items.add(e);
  }
  final groups = map.values.toList();
  for (final g in groups) {
    g.items.sort((a, b) => _dateOf(b).compareTo(_dateOf(a)));
  }
  groups.sort((a, b) => _dateOf(b.items.first).compareTo(_dateOf(a.items.first)));
  return groups;
}

/// dd/mm/yyyy in local time (website `toLocaleDateString('en-GB')`).
String expenseDateLabel(dynamic raw) {
  final d = DateTime.tryParse('${raw ?? ''}')?.toLocal();
  if (d == null) return '';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${d.year}';
}
