import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/app/components/voice_order_button.dart';

void main() {
  final menu = [
    {'_id': 'a', 'name': 'Noodles', 'basePrice': 120},
    {'_id': 'b', 'name': 'Momos', 'branchName': 'Chilli Momos', 'branchPrice': 90, 'basePrice': 80},
    {'_id': 'c', 'name': 'Coffee', 'branchPrice': 0, 'basePrice': 60},
  ];

  test('name and price follow the website fallbacks', () {
    expect(voiceItemName(menu[1]), 'Chilli Momos');
    expect(voiceItemName(menu[0]), 'Noodles');
    expect(voiceItemPrice(menu[1]), 90);
    expect(voiceItemPrice(menu[2]), 60); // branchPrice 0 is falsy
    expect(voiceItemPrice({}), 0);
  });

  test('AI items map onto the menu and unknown ids are dropped', () {
    final ordered = voiceOrderedFromAi([
      {'itemId': 'b', 'quantity': 2},
      {'itemId': 'zzz', 'quantity': 1},
      {'itemId': 'a'},
    ], menu);
    expect(ordered, [
      {'itemId': 'b', 'name': 'Chilli Momos', 'quantity': 2, 'price': 90},
      {'itemId': 'a', 'name': 'Noodles', 'quantity': 1, 'price': 120},
    ]);
  });

  test('suggestions skip ordered items and default the reason', () {
    final ordered = voiceOrderedFromAi([{'itemId': 'a', 'quantity': 1}], menu);
    final related = voiceRelatedFromAi([
      {'itemId': 'a', 'reason': 'x'},
      {'itemId': 'c'},
      {'itemId': 'b', 'reason': 'Spicy pick'},
    ], menu, ordered);
    expect(related.map((r) => r['itemId']), ['c', 'b']);
    expect(related.first['reason'], 'Similar item');
    expect(related.last['reason'], 'Spicy pick');
  });

  test('manual picks merge into the voice cart', () {
    final cart = [
      {'itemId': 'a', 'name': 'Noodles', 'quantity': 1, 'price': 120},
    ];
    final merged = voiceMergeCart(cart, [
      {'_id': 'a', 'name': 'Noodles', 'quantity': 2, 'basePrice': 120},
      {'_id': 'c', 'name': 'Coffee', 'quantity': 1, 'basePrice': 60},
    ]);
    expect(merged.map((m) => [m['itemId'], m['quantity']]), [
      ['a', 3],
      ['c', 1],
    ]);
    expect(cart.first['quantity'], 1); // original untouched
  });

  test('blank customer name becomes Guest + last 4 ms digits', () {
    expect(voiceFinalCustomerName('  Rahul '), 'Rahul');
    expect(
      voiceFinalCustomerName('', DateTime.fromMillisecondsSinceEpoch(1734567891234)),
      'Guest 1234',
    );
  });
}
