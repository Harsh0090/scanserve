import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/utils/games_logic.dart';

void main() {
  test('minutes round up and cost is per minute', () {
    final s = DateTime(2026, 12, 17, 10);
    expect(gameBillMinutes(s, s.add(const Duration(minutes: 10))), 10);
    expect(gameBillMinutes(s, s.add(const Duration(minutes: 10, seconds: 1))), 11);
    expect(gameCost(11, 4), 44.0);
    expect(gameCost(3, 2.333), 7.0);
  });

  test('timer text', () {
    expect(gameTimerText(const Duration(minutes: 5, seconds: 7)), '05:07');
    expect(gameTimerText(const Duration(hours: 1, minutes: 2, seconds: 3)), '01:02:03');
  });

  test('food from orders keeps session prices and line names', () {
    final orders = [
      {
        'items': [
          {'_id': 'l1', 'item': {'_id': 'i1', 'branchName': 'Fries', 'branchPrice': 90}, 'quantity': 2},
          {'_id': 'l2', 'item': 'i2', 'name': 'Tea', 'basePrice': 20, 'quantity': 1},
        ]
      }
    ];
    final out = foodFromOrders(orders, [
      {'name': 'Fries', 'price': 80, 'qty': 1}
    ]);
    expect(out[0], {'_id': 'i1', 'name': 'Fries', 'price': 80, 'qty': 2});
    expect(out[1], {'_id': 'i2', 'name': 'Tea', 'price': 20, 'qty': 1});
    expect(foodSig(out), foodSig([out[1], out[0]]));
    expect(foodTotalOf(out), 180);
    expect(foodCountOf(out), 3);
  });

  test('session orders: linked ids first, else name + pickup + unpaid + total', () {
    final live = [
      {'_id': 'a', 'customerName': 'Ravi', 'subTotal': 100, 'paymentStatus': 'PENDING'},
      {'_id': 'b', 'customerName': 'ravi ', 'subTotal': 100.2, 'paymentStatus': 'PENDING'},
      {'_id': 'c', 'customerName': 'Ravi', 'subTotal': 100, 'paymentStatus': 'PAID'},
      {'_id': 'd', 'customerName': 'Ravi', 'subTotal': 100, 'tableNumber': '4'},
    ];
    final session = {
      'label': 'Ravi',
      'foodOrderIds': ['b'],
      'foodItems': [
        {'name': 'x', 'price': 50, 'qty': 2}
      ],
    };
    expect(findSessionOrders(session, live, gameLinkedIds(session, ['b', 'z'])).map((o) => o['_id']), ['b']);
    expect(findSessionOrders(session, live, []).map((o) => o['_id']), ['a', 'b']);
    expect(findSessionOrders({'label': 'Ravi'}, live, []), isEmpty);
  });

  test('history filters', () {
    final ended = [
      {'label': 'Amit', 'gameItem': {'name': 'Snooker'}, 'foodItems': [{'name': 'x', 'price': 1, 'qty': 1}]},
      {'label': 'Zoya', 'gameItem': {'name': 'UNO'}, 'foodItems': []},
    ];
    expect(filterGameHistory(ended, search: 'am').length, 1);
    expect(filterGameHistory(ended, game: 'UNO').single['label'], 'Zoya');
    expect(filterGameHistory(ended, food: 'with_food').single['label'], 'Amit');
    expect(filterGameHistory(ended, food: 'no_food').single['label'], 'Zoya');
    expect(filterGameHistory(ended, food: 'game_income').length, 2);
  });

  test('pay later helpers', () {
    expect(payLaterRemaining(500, ''), isNull);
    expect(payLaterRemaining(500, '200'), 300);
    expect(payLaterRemaining(500, '900'), 0);
    expect(payLaterSuggestions(['Ravi', 'Ravina', 'Amit'], 'ravi'), ['Ravina']);
    expect(payLaterSuggestions(['Ravi'], ' '), isEmpty);
  });
}
