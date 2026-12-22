// Which orders the ringing alarm (OrderAlarmService) is still ringing for,
// and when another device has already dealt with one.
//
// An owner is usually logged in on several phones plus the website. When the
// order is accepted / declined / moved on anywhere, every other device must
// stop ringing for it. "Dealt with" = the order's status is no longer the one
// it had when the ring started, or it left the live list (served/cancelled).
// Comparing against the starting status (instead of "!= NEW") keeps
// quick-mode restaurants working: their orders are created as PREPARING.
//
// Pure Dart (no plugins) so it is unit-tested and usable from the alarm's
// foreground-service isolate.

/// Orders that ring until someone acts on them.
const Set<String> alarmFinalStatuses = {'SERVED', 'CANCELLED'};

/// /api/admin/orders/live answers a bare list; older builds wrapped it as
/// `{count, orders}`. Returns null when [res] is neither (= unknown, so
/// callers must not treat orders as gone).
List? liveOrdersFrom(dynamic res) {
  if (res is List) return res;
  if (res is Map && res['orders'] is List) return res['orders'] as List;
  return null;
}

class PendingAlarmOrder {
  final String orderId;
  final String type; // NEW | READY | UPDATE
  final String title;
  final String body;

  /// Status when the ring started; null until known.
  String? baseline;

  PendingAlarmOrder({
    required this.orderId,
    required this.type,
    required this.title,
    required this.body,
    this.baseline,
  });
}

class AlarmPendingOrders {
  /// Insertion order = arrival order; the last one is the newest.
  final Map<String, PendingAlarmOrder> _orders = {};

  bool get isEmpty => _orders.isEmpty;
  int get length => _orders.length;
  Iterable<String> get ids => _orders.keys;
  bool contains(String id) => _orders.containsKey(id);
  PendingAlarmOrder? operator [](String id) => _orders[id];

  /// Newest order still ringing (what the notification should show).
  PendingAlarmOrder? get newest => _orders.isEmpty ? null : _orders.values.last;

  void track(PendingAlarmOrder order) {
    if (order.orderId.isEmpty) return;
    final existing = _orders.remove(order.orderId);
    // A repeat push (e.g. UPDATE) keeps the first known baseline.
    order.baseline ??= existing?.baseline;
    _orders[order.orderId] = order;
  }

  bool remove(String id) => _orders.remove(id) != null;

  void clear() => _orders.clear();

  /// Applies a successful live-orders response. Returns the orders that were
  /// dealt with elsewhere (and removes them). Orders whose baseline was
  /// unknown get it set from this response instead.
  List<PendingAlarmOrder> applyLive(List live) {
    final byId = <String, Map>{};
    for (final o in live) {
      if (o is Map && o['_id'] != null) byId['${o['_id']}'] = o;
    }
    final handled = <PendingAlarmOrder>[];
    for (final p in _orders.values) {
      final o = byId[p.orderId];
      if (o == null) {
        handled.add(p); // served / cancelled / gone
        continue;
      }
      final status = '${o['status'] ?? ''}';
      if (p.baseline == null) {
        p.baseline = status;
      } else if (status.isNotEmpty && status != p.baseline) {
        handled.add(p);
      }
    }
    for (final h in handled) {
      _orders.remove(h.orderId);
    }
    return handled;
  }

  /// Applies a socket `order_status_changed` / `order_cancelled`. Returns
  /// the order if it was ringing here and is now dealt with (and removed).
  PendingAlarmOrder? applyStatusEvent(String orderId,
      {String? status, bool cancelled = false}) {
    final p = _orders[orderId];
    if (p == null) return null;
    final s = status ?? '';
    final done = cancelled ||
        alarmFinalStatuses.contains(s) ||
        (p.baseline != null && s.isNotEmpty && s != p.baseline);
    if (!done) return null;
    _orders.remove(orderId);
    return p;
  }

  /// Is the notification Android showed by itself for a push (the server's
  /// `notification` block, tag "FCM-Notification:…") the copy of [handled]?
  /// Matched on title + text ("₹15 • 👤 Name"); never when an order still
  /// ringing here has the same text.
  bool isSystemCopyOf({
    required String? tag,
    required String? title,
    required String? body,
    required PendingAlarmOrder handled,
  }) {
    if (tag == null || !tag.startsWith('FCM-Notification')) return false;
    if (handled.body.isEmpty || body != handled.body) return false;
    if (handled.title.isNotEmpty && title != null && title != handled.title) {
      return false;
    }
    return !_orders.values.any((o) => o.body == body);
  }
}

/// A NEW-order push for an order that is already past its first step
/// somewhere else (push delayed by Doze, owner accepted on the website…)
/// must not start ringing at all. PREPARING is allowed: quick-mode
/// restaurants create orders in that status.
bool newOrderAlreadyHandled(Map? liveOrder) {
  if (liveOrder == null) return false;
  final s = '${liveOrder['status'] ?? ''}';
  return s == 'ACCEPTED' || s == 'READY' || alarmFinalStatuses.contains(s);
}
