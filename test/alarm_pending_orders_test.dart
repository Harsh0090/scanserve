import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/services/alarm_pending_orders.dart';

PendingAlarmOrder p(String id, {String? baseline, String type = 'NEW'}) =>
    PendingAlarmOrder(orderId: id, type: type, title: 't$id', body: 'b$id', baseline: baseline);

void main() {
  test('liveOrdersFrom accepts both response shapes', () {
    expect(liveOrdersFrom([1]), [1]);
    expect(liveOrdersFrom({'orders': [2]}), [2]);
    expect(liveOrdersFrom({'message': 'x'}), isNull);
    expect(liveOrdersFrom(null), isNull);
  });

  test('accepted elsewhere → handled; untouched order keeps ringing', () {
    final a = AlarmPendingOrders()
      ..track(p('o1', baseline: 'NEW'))
      ..track(p('o2', baseline: 'NEW'));
    final handled = a.applyLive([
      {'_id': 'o1', 'status': 'ACCEPTED'},
      {'_id': 'o2', 'status': 'NEW'},
    ]);
    expect(handled.map((h) => h.orderId), ['o1']);
    expect(a.ids, ['o2']);
  });

  test('declined / served elsewhere = gone from the live list → handled', () {
    final a = AlarmPendingOrders()..track(p('o1', baseline: 'NEW'));
    expect(a.applyLive([]).map((h) => h.orderId), ['o1']);
    expect(a.isEmpty, isTrue);
  });

  test('unknown baseline is learned first, change detected later', () {
    final a = AlarmPendingOrders()..track(p('o1'));
    expect(a.applyLive([{'_id': 'o1', 'status': 'PREPARING'}]), isEmpty);
    expect(a['o1']!.baseline, 'PREPARING'); // quick mode starts here
    expect(a.applyLive([{'_id': 'o1', 'status': 'PREPARING'}]), isEmpty);
    expect(a.applyLive([{'_id': 'o1', 'status': 'READY'}]).single.orderId, 'o1');
  });

  test('socket events', () {
    final a = AlarmPendingOrders()
      ..track(p('o1', baseline: 'NEW'))
      ..track(p('o2'))
      ..track(p('o3', baseline: 'NEW'));
    expect(a.applyStatusEvent('zz', status: 'ACCEPTED'), isNull); // not ringing
    expect(a.applyStatusEvent('o1', status: 'NEW'), isNull);
    expect(a.applyStatusEvent('o1', status: 'ACCEPTED'), isNotNull);
    // baseline unknown: only final statuses / cancel count
    expect(a.applyStatusEvent('o2', status: 'ACCEPTED'), isNull);
    expect(a.applyStatusEvent('o2', cancelled: true), isNotNull);
    expect(a.applyStatusEvent('o3', status: 'SERVED'), isNotNull);
    expect(a.isEmpty, isTrue);
  });

  test('newest is the last order to arrive; repeat push keeps baseline', () {
    final a = AlarmPendingOrders()
      ..track(p('o1', baseline: 'NEW'))
      ..track(p('o2', baseline: 'NEW'));
    expect(a.newest!.orderId, 'o2');
    a.track(p('o1', type: 'UPDATE')); // re-push for o1
    expect(a.newest!.orderId, 'o1');
    expect(a['o1']!.baseline, 'NEW');
    a.remove('o1');
    expect(a.newest!.orderId, 'o2');
  });

  test('newOrderAlreadyHandled', () {
    expect(newOrderAlreadyHandled(null), isFalse);
    expect(newOrderAlreadyHandled({'status': 'NEW'}), isFalse);
    expect(newOrderAlreadyHandled({'status': 'PREPARING'}), isFalse);
    expect(newOrderAlreadyHandled({'status': 'ACCEPTED'}), isTrue);
    expect(newOrderAlreadyHandled({'status': 'CANCELLED'}), isTrue);
  });

  test('system copy of a handled order is matched by its text', () {
    final a = AlarmPendingOrders()
      ..track(PendingAlarmOrder(orderId: 'o1', type: 'NEW', title: 'New', body: '₹15 • 👤 Ravi', baseline: 'NEW'))
      ..track(PendingAlarmOrder(orderId: 'o2', type: 'NEW', title: 'New', body: '₹15 • 👤 Asha', baseline: 'NEW'));
    final h = a.applyLive([{'_id': 'o2', 'status': 'NEW'}]).single;
    bool copy(String? tag, String? title, String? body) =>
        a.isSystemCopyOf(tag: tag, title: title, body: body, handled: h);
    expect(copy('FCM-Notification:1', 'New', '₹15 • 👤 Ravi'), isTrue);
    expect(copy('FCM-Notification:1', 'New', '₹15 • 👤 Asha'), isFalse); // other order
    expect(copy(null, 'New', '₹15 • 👤 Ravi'), isFalse); // app's own notification
    expect(copy('FCM-Notification:1', 'Ready', '₹15 • 👤 Ravi'), isFalse);
    // another still-ringing order with the same text → keep it
    a.track(PendingAlarmOrder(orderId: 'o3', type: 'NEW', title: 'New', body: '₹15 • 👤 Ravi'));
    expect(copy('FCM-Notification:1', 'New', '₹15 • 👤 Ravi'), isFalse);
  });
}
