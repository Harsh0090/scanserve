import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/utils/expense_groups.dart';

void main() {
  group('expenseQuickRange', () {
    final now = DateTime(2026, 3, 1, 23, 45); // late night, 1st of month

    test('today / yesterday use the local date', () {
      expect(expenseQuickRange('today', now), (from: DateTime(2026, 3, 1), to: DateTime(2026, 3, 1)));
      expect(expenseQuickRange('yesterday', now), (from: DateTime(2026, 2, 28), to: DateTime(2026, 2, 28)));
    });

    test('7 days includes today', () {
      expect(expenseQuickRange('week', now), (from: DateTime(2026, 2, 23), to: DateTime(2026, 3, 1)));
    });

    test('this month / last month', () {
      expect(expenseQuickRange('month', now), (from: DateTime(2026, 3, 1), to: DateTime(2026, 3, 1)));
      expect(expenseQuickRange('lastmonth', now), (from: DateTime(2026, 2, 1), to: DateTime(2026, 2, 28)));
      expect(expenseQuickRange('lastmonth', DateTime(2026, 1, 15)),
          (from: DateTime(2025, 12, 1), to: DateTime(2025, 12, 31)));
    });

    test('unknown key', () {
      expect(expenseQuickRange('custom', now), isNull);
    });
  });

  group('groupExpenses', () {
    final list = [
      {'_id': 'a', 'category': 'MILK', 'amount': 50, 'expenseDate': '2026-03-01T00:00:00.000Z'},
      {'_id': 'b', 'category': 'RENT', 'amount': 1000, 'expenseDate': '2026-02-01T00:00:00.000Z'},
      {'_id': 'c', 'category': 'MILK', 'amount': '30', 'expenseDate': '2026-02-20T00:00:00.000Z'},
      {'_id': 'd', 'category': 'OTHER', 'title': ' Plumber ', 'amount': 200, 'expenseDate': '2026-02-25T00:00:00.000Z'},
      {'_id': 'e', 'category': 'OTHER', 'title': 'plumber', 'amount': 100, 'expenseDate': '2026-02-10T00:00:00.000Z'},
      {'_id': 'f', 'category': 'OTHER', 'title': 'Painter', 'amount': 300, 'expenseDate': '2026-02-11T00:00:00.000Z'},
    ];

    test('same category grouped, totals summed, newest first', () {
      final g = groupExpenses(list);
      expect(g.map((x) => x.key).toList(),
          ['milk', 'OTHER:plumber', 'OTHER:painter', 'rent']);
      final milk = g.first;
      expect(milk.total, 80);
      expect(milk.items.map((e) => e['_id']).toList(), ['a', 'c']);
    });

    test('OTHER is grouped by title (case-insensitive, trimmed)', () {
      final plumber = groupExpenses(list).firstWhere((x) => x.key == 'OTHER:plumber');
      expect(plumber.label, 'Plumber');
      expect(plumber.total, 300);
      expect(plumber.items.length, 2);
    });

    test('niceName replaces underscores', () {
      final g = groupExpenses([
        {'category': 'RAW_MATERIAL', 'amount': 1, 'expenseDate': '2026-01-01'}
      ]);
      expect(g.single.niceName, 'RAW MATERIAL');
    });
  });

  test('expenseDateLabel is dd/mm/yyyy', () {
    expect(expenseDateLabel('2026-03-05'), '05/03/2026');
    expect(expenseDateLabel(null), '');
  });
}
