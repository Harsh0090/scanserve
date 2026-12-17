import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/app/dashboard/analytics/customers_section.dart';

void main() {
  final customers = <Map>[
    {'name': 'Asha', 'phone': '9876500001', 'visits': 3, 'orders': 4, 'totalSpent': 900, 'payLater': 0, 'lastVisit': '2026-12-01T10:00:00Z'},
    {'name': 'Ravi', 'phone': '9876500002', 'visits': 3, 'orders': 3, 'totalSpent': 1200, 'payLater': 100, 'lastVisit': '2026-11-20T10:00:00Z'},
    {'name': 'Guest', 'phone': '9876500003', 'visits': 1, 'orders': 1, 'totalSpent': 100, 'payLater': 2000, 'lastVisit': '2026-12-10T10:00:00Z'},
  ];

  test('sort by visits, ties by spent', () {
    expect(sortCustomers(customers, 'visits').map((c) => c['name']), ['Ravi', 'Asha', 'Guest']);
  });

  test('sort by spend includes pay later', () {
    expect(sortCustomers(customers, 'spend').map((c) => c['name']), ['Guest', 'Ravi', 'Asha']);
  });

  test('sort by recent', () {
    expect(sortCustomers(customers, 'recent').map((c) => c['name']), ['Guest', 'Asha', 'Ravi']);
  });

  test('search by name or phone digits', () {
    expect(customerMatches(customers[0], 'ash'), isTrue);
    expect(customerMatches(customers[1], '500002'), isTrue);
    expect(customerMatches(customers[1], '98765-00002'), isTrue); // digits only, like the website
    expect(customerMatches(customers[1], 'zzz'), isFalse);
    expect(customerMatches(customers[1], ''), isTrue);
  });

  test('csv quotes names and formats dates', () {
    final csv = customersCsv([
      {'name': 'A "B"', 'phone': '1', 'visits': 1, 'orders': 1, 'totalSpent': 5, 'payLater': 0, 'firstVisit': '2026-12-05', 'lastVisit': '2026-12-05'}
    ]);
    expect(csv.split('\n').last, '"A ""B""",1,1,1,5,0,05 Dec 2026,05 Dec 2026');
  });

  test('whatsapp link drops Guest name', () {
    final u = whatsAppLink(customers[2]).toString();
    expect(u, startsWith('https://wa.me/919876500003?text='));
    expect(Uri.decodeComponent(u.split('text=').last), startsWith('Hi, thank you'));
  });
}
