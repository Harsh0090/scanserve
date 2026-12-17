// Pure helpers for the Games billing screen — port of the logic in the
// website's app/components/GamesPage.jsx (live part, 2026-12-08).
import 'dart:math' as math;

double _num(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _int(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// Minutes billed for a session: rounded UP to the next minute (website
/// Math.ceil(ms / 60000)).
int gameBillMinutes(DateTime start, DateTime end) {
  final ms = end.difference(start).inMilliseconds;
  return (ms / 60000).ceil();
}

/// Cost = minutes × rate, rounded to paise (website toFixed(2)).
double gameCost(int minutes, dynamic ratePerMinute) =>
    double.parse((minutes * _num(ratePerMinute)).toStringAsFixed(2));

/// Live timer text: "mm:ss" or "hh:mm:ss" once an hour has passed.
String gameTimerText(Duration elapsed) {
  final s = math.max(0, elapsed.inSeconds);
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${h > 0 ? '${pad(h)}:' : ''}${pad(m)}:${pad(sec)}';
}

double foodTotalOf(List? foodItems) => (foodItems ?? const [])
    .whereType<Map>()
    .fold<double>(0, (s, f) => s + _num(f['price']) * _int(f['qty']));

int foodCountOf(List? foodItems) =>
    (foodItems ?? const []).whereType<Map>().fold<int>(0, (n, f) => n + _int(f['qty']));

/// Name of an order line (website lineName).
String gameLineName(dynamic it) {
  if (it is! Map) return '';
  final item = it['item'];
  if (item is Map && (item['branchName'] ?? '').toString().isNotEmpty) return '${item['branchName']}';
  return '${it['name'] ?? ''}';
}

/// Food list of a session rebuilt from its linked live orders (website
/// foodFromOrders): keeps the price already on the session for the same name.
List<Map<String, dynamic>> foodFromOrders(List orders, [List? existing]) {
  final prev = (existing ?? const []).whereType<Map>().toList();
  final out = <Map<String, dynamic>>[];
  for (final o in orders.whereType<Map>()) {
    for (final it in (o['items'] is List ? o['items'] as List : const []).whereType<Map>()) {
      final name = gameLineName(it);
      Map? p;
      for (final f in prev) {
        if (f['name'] == name) {
          p = f;
          break;
        }
      }
      final item = it['item'];
      out.add({
        '_id': (item is Map ? item['_id'] : item) ?? it['_id'],
        'name': name,
        'price': p != null
            ? p['price']
            : (item is Map && item['branchPrice'] != null && _num(item['branchPrice']) != 0
                ? item['branchPrice']
                : (it['basePrice'] ?? 0)),
        'qty': it['quantity'],
      });
    }
  }
  return out;
}

/// Order-independent signature of a food list (name|qty).
String foodSig(List? arr) {
  final parts = (arr ?? const []).whereType<Map>().map((f) => '${f['name']}|${f['qty']}').toList()..sort();
  return parts.join(',');
}

/// Linked order ids: saved on the server (session.foodOrderIds) + saved on this device.
List<String> gameLinkedIds(Map session, List<String> local) {
  final ids = <String>[];
  for (final id in [
    ...((session['foodOrderIds'] is List ? session['foodOrderIds'] as List : const []).map((e) => '$e')),
    ...local,
  ]) {
    if (!ids.contains(id)) ids.add(id);
  }
  return ids;
}

/// Live orders that belong to a session (website findSessionOrders): linked
/// ids first; otherwise same name + pickup + unpaid + same food total.
List<Map> findSessionOrders(Map session, List live, List<String> linkedIds) {
  final orders = live.whereType<Map>().toList();
  if (linkedIds.isNotEmpty) {
    return orders.where((o) => linkedIds.contains('${o['_id']}')).toList();
  }
  final foodTotal = foodTotalOf(session['foodItems'] as List?);
  if (foodTotal <= 0) return [];
  final label = '${session['label'] ?? ''}'.trim();
  final name = (label.isEmpty ? 'Game Session' : label).toLowerCase();
  return orders.where((o) {
    final table = o['tableNumber'];
    final noTable = table == null || '$table'.isEmpty;
    return noTable &&
        o['paymentStatus'] != 'PAID' &&
        o['paymentStatus'] != 'PAY_LATER' &&
        '${o['customerName'] ?? ''}'.trim().toLowerCase() == name &&
        (_num(o['subTotal']) - foodTotal).abs() < 0.5;
  }).toList();
}

/// Session history filters (website: search on label, game name, food filter).
List<Map> filterGameHistory(
  List<Map> ended, {
  String search = '',
  String game = 'all',
  String food = 'all',
}) {
  final q = search.toLowerCase();
  return ended.where((s) {
    final label = '${s['label'] ?? ''}'.toLowerCase();
    final matchSearch = q.isEmpty || label.contains(q);
    final gi = s['gameItem'];
    final matchGame = game == 'all' || (gi is Map && gi['name'] == game);
    final hasFood = (s['foodItems'] is List) && (s['foodItems'] as List).isNotEmpty;
    final matchFood = food == 'all' || food == 'game_income' || (food == 'with_food' ? hasFood : !hasFood);
    return matchSearch && matchGame && matchFood;
  }).toList();
}

/// Pay-later partial payment: remaining amount, or null when nothing typed.
double? payLaterRemaining(double grandTotal, String paidNow) {
  final p = double.tryParse(paidNow);
  if (grandTotal <= 0 || paidNow.isEmpty || p == null) return null;
  return math.max(0, grandTotal - p);
}

/// Pay-later suggestions: names containing the typed text, not equal to it.
List<String> payLaterSuggestions(List<String> names, String typed) {
  final t = typed.trim().toLowerCase();
  if (t.isEmpty) return [];
  return names.where((n) => n.toLowerCase().contains(t) && n.toLowerCase() != t).take(5).toList();
}
