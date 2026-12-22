// Games billing — port of the website's app/dashboard/games (GamesGate +
// the live part of components/GamesPage.jsx, 2026-12-08).
//
// Timed sessions (snooker, UNO, …) billed per minute, rounded up. Food for a
// session is a real POSTPAID pickup order in Live Orders (goes to the kitchen
// and prints its KOT through the normal new-order path) that is linked to the
// session and kept in sync with it; settling the game bill settles that order
// too.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../services/live_socket.dart';
import '../../../utils/apiClient.dart';
import '../../../utils/games_logic.dart';
import '../../../utils/order_edit_auth.dart';
import '../../components/menu_modal_route.dart';
import '../../context/AuthContext.dart';

const _orange = Color(0xFFFF4D00);
const _navy = Color(0xFF0F172A);
const _slate400 = Color(0xFF94A3B8);
const _slate100 = Color(0xFFF1F5F9);
const _slate50 = Color(0xFFF8FAFC);

double _num(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
String _money(dynamic v) {
  final d = _num(v);
  return d == d.roundToDouble() ? d.toStringAsFixed(0) : '$d';
}

Map<String, dynamic>? _userData(Map<String, dynamic>? user) {
  if (user == null) return null;
  final d = user['data'];
  return d is Map<String, dynamic> ? d : user;
}

// ─── Session ↔ food order link saved on this device (website localStorage) ──
String _linkKey(String sessionId) => 'gameFoodOrders:$sessionId';

Future<List<String>> _readFoodOrders(String sessionId) async {
  try {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_linkKey(sessionId));
    if (raw == null) return [];
    return (jsonDecode(raw) as List).map((e) => '$e').toList();
  } catch (_) {
    return [];
  }
}

Future<void> _rememberFoodOrder(String sessionId, String? orderId) async {
  if (sessionId.isEmpty || orderId == null || orderId.isEmpty) return;
  try {
    final cur = await _readFoodOrders(sessionId);
    if (!cur.contains(orderId)) {
      final p = await SharedPreferences.getInstance();
      await p.setString(_linkKey(sessionId), jsonEncode([...cur, orderId]));
    }
  } catch (_) {}
}

Future<void> _forgetFoodOrders(String sessionId) async {
  try {
    final p = await SharedPreferences.getInstance();
    await p.remove(_linkKey(sessionId));
  } catch (_) {}
}

Future<List<String>> _linkedIdsOf(Map s) async =>
    gameLinkedIds(s, await _readFoodOrders('${s['_id']}'));

Future<List?> _liveOrders() async {
  try {
    final d = await apiFetch('/api/admin/orders/live');
    return d is List ? d : null;
  } catch (_) {
    return null;
  }
}

String _newClientOrderId() {
  final r = math.Random();
  return 'c_${DateTime.now().millisecondsSinceEpoch}_${r.nextInt(1 << 32).toRadixString(36)}';
}

// ─── Gate ────────────────────────────────────────────────────────────────────
class GamesPage extends ConsumerWidget {
  const GamesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    final u = _userData(auth.user);
    if (u == null) {
      return const Center(child: CircularProgressIndicator(color: _orange));
    }
    if (u['hasGames'] != true) {
      return Container(
        color: _slate50,
        alignment: Alignment.center,
        padding: EdgeInsets.all(24.r),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 380),
          padding: EdgeInsets.all(28.r),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(24.r),
            border: Border.all(color: _slate100),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('GAMES BILLING IS NOT ENABLED',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.w900, color: const Color(0xFF1E293B))),
              SizedBox(height: 8.h),
              Text(
                'This account does not have Games Billing turned on. Please contact support to enable it.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.bold, color: _slate400),
              ),
            ],
          ),
        ),
      );
    }
    return _GamesBody(
      role: '${u['role'] ?? ''}',
      viewOnly: isViewOnlyOrders(u),
    );
  }
}

class _GamesBody extends StatefulWidget {
  final String role;
  final bool viewOnly;
  const _GamesBody({required this.role, this.viewOnly = false});

  @override
  State<_GamesBody> createState() => _GamesBodyState();
}

class _GamesBodyState extends State<_GamesBody> with WidgetsBindingObserver {
  List<Map<String, dynamic>> _games = [];
  List<Map<String, dynamic>> _sessions = [];
  bool _loading = true;

  // inline edit
  String? _editingId;
  final _editName = TextEditingController();
  final _editRate = TextEditingController();

  // history
  bool _showHistory = false;
  final _historySearch = TextEditingController();
  String _gameFilter = 'all';
  String _foodFilter = 'all';
  String _dateFilter = 'today';

  bool _syncing = false;
  Timer? _syncTimer;
  StreamSubscription? _refetchSub;

  bool get _isOwner => widget.role == 'owner';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadAll();
    // Keep each live session's food equal to its Live Orders order(s).
    _syncTimer = Timer.periodic(const Duration(seconds: 10), (_) => _syncFoodWithLive(_sessions));
    _refetchSub = LiveEvents.on({LiveEvents.ordersRefetch}).listen((_) => _syncFoodWithLive(_sessions));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _syncFoodWithLive(_sessions); // website: window focus
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncTimer?.cancel();
    _refetchSub?.cancel();
    _editName.dispose();
    _editRate.dispose();
    _historySearch.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false, int seconds = 3}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      duration: Duration(seconds: seconds),
      backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
    ));
  }

  String _err(Object e, String fallback) {
    if (e is ApiException && e.message.isNotEmpty) return e.message;
    return fallback;
  }

  List<Map<String, dynamic>> _maps(dynamic res) {
    final d = res is Map ? res['data'] : null;
    return d is List ? d.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList() : [];
  }

  Future<void> _loadAll([String? dateFilter]) async {
    final df = dateFilter ?? _dateFilter;
    if (mounted) setState(() => _loading = _games.isEmpty && _sessions.isEmpty);
    try {
      final res = await Future.wait([
        apiFetch('/api/games'),
        apiFetch('/api/games/sessions?date=$df'),
      ]);
      if (!mounted) return;
      final list = _maps(res[1]);
      setState(() {
        _games = _maps(res[0]);
        _sessions = list;
      });
      _syncFoodWithLive(list);
    } catch (_) {
      _toast('Failed to load games', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _patchSession(String id, Map<String, dynamic> patch) {
    if (!mounted) return;
    setState(() {
      _sessions = [
        for (final s in _sessions) '${s['_id']}' == id ? {...s, ...patch} : s,
      ];
    });
  }

  // ── Food ↔ Live Orders sync ──────────────────────────────────────────────
  Future<void> _syncFoodWithLive(List<Map<String, dynamic>> list) async {
    if (_syncing || !mounted) return;
    final todo = <(Map<String, dynamic>, List<String>)>[];
    for (final s in list.where((s) => s['status'] == 'active')) {
      final ids = await _linkedIdsOf(s);
      if (ids.isNotEmpty) todo.add((s, ids));
    }
    if (todo.isEmpty) return;
    _syncing = true;
    try {
      final live = await _liveOrders();
      if (live == null) return; // unknown → change nothing
      final byId = {for (final o in live.whereType<Map>()) '${o['_id']}': o};
      for (final (s, ids) in todo) {
        final orders = ids.map((id) => byId[id]).whereType<Map>().where((o) => o['status'] != 'CANCELLED').toList();
        final next = foodFromOrders(orders, s['foodItems'] as List?);
        if (foodSig(next) == foodSig(s['foodItems'] as List?)) continue;
        try {
          await apiFetch('/api/games/session/${s['_id']}/food-items', method: 'PATCH', data: {'foodItems': next});
          _patchSession('${s['_id']}', {'foodItems': next});
        } catch (_) {}
      }
    } catch (_) {
    } finally {
      _syncing = false;
    }
  }

  Future<void> _saveFoodItems(String sessionId, List<Map<String, dynamic>> foodItems, String? orderId) async {
    try {
      await apiFetch('/api/games/session/$sessionId/food-items',
          method: 'PATCH', data: {'foodItems': foodItems, 'orderId': orderId});
      final s = _sessions.firstWhere((x) => '${x['_id']}' == sessionId, orElse: () => {});
      _patchSession(sessionId, {
        'foodItems': foodItems,
        if (orderId != null) 'foodOrderIds': [...((s['foodOrderIds'] as List?) ?? const []), orderId],
      });
      _toast(foodItems.isEmpty ? 'Food items cleared' : '${foodCountOf(foodItems)} food item(s) saved');
    } catch (_) {
      _toast('Failed to save food items', error: true);
    }
  }

  // "View Only Orders" (owner turns it on in Staff Manager): no food add / remove.
  bool get _viewOnly => widget.viewOnly;

  bool _blockViewOnly() {
    if (!_viewOnly) return false;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text(viewOnlyOrdersMessage)),
    );
    return true;
  }

  void _openFoodPicker(Map<String, dynamic> session) {
    if (_blockViewOnly()) return;
    showMenuModalFullScreen(
      context,
      onCartConfirmed: (cart) => _onFoodCart(session, cart),
    );
  }

  Future<void> _onFoodCart(Map<String, dynamic> session, List<dynamic> cart) async {
    final items = cart.whereType<Map>().toList();
    final foodItems = [
      for (final i in items)
        {
          '_id': i['_id'],
          'name': i['name'] ?? i['branchName'],
          'price': (i['basePrice'] != null && _num(i['basePrice']) != 0)
              ? i['basePrice']
              : (i['branchPrice'] ?? 0),
          'qty': i['quantity'],
        }
    ];
    final label = '${session['label'] ?? ''}'.trim();
    String? createdOrderId;
    try {
      final res = await apiFetch('/api/orders', method: 'POST', data: {
        'placedBy': 'STAFF',
        'customerName': label.isEmpty ? 'Game Session' : label,
        'customerPhone': null,
        'tableNumber': null,
        'paymentMode': 'POSTPAID',
        'clientOrderId': _newClientOrderId(),
        'items': [
          for (final i in items)
            {
              'itemId': '${i['_id']}',
              'quantity': i['quantity'],
              'isUpsell': false,
              if ((i['note'] ?? '').toString().isNotEmpty) ...{
                'note': i['note'],
                'notes': i['note'],
                'instruction': i['note'],
              },
            }
        ],
      });
      final o = res is Map ? res : null;
      final inner = o?['order'] is Map ? o!['order'] : (o?['data'] is Map ? o!['data'] : null);
      final id = o?['_id'] ?? o?['orderId'] ?? inner?['_id'];
      createdOrderId = id?.toString();
      _toast('Food order sent to kitchen 🍴');
      LiveEvents.requestOrdersRefetch();
    } catch (e) {
      debugPrint('Game food order failed: $e');
      _toast('Order failed — items saved to bill only', error: true);
    }
    final sid = '${session['_id']}';
    await _rememberFoodOrder(sid, createdOrderId);
    await _saveFoodItems(sid, foodItems, createdOrderId);
  }

  /// ✕ on a food chip: also remove that item from the Live Orders order.
  Future<void> _removeFoodItem(Map<String, dynamic> session, int index) async {
    if (_blockViewOnly()) return;
    final food = (session['foodItems'] as List?) ?? const [];
    if (index >= food.length) return;
    final fi = food[index] as Map;
    final ids = await _linkedIdsOf(session);
    if (ids.isNotEmpty) {
      try {
        final live = await _liveOrders();
        if (live != null) {
          for (final id in ids) {
            final o = live.whereType<Map>().firstWhere((x) => '${x['_id']}' == id, orElse: () => {});
            if (o.isEmpty) continue;
            final line = ((o['items'] as List?) ?? const [])
                .whereType<Map>()
                .firstWhere((it) => gameLineName(it) == fi['name'], orElse: () => {});
            if (line.isNotEmpty) {
              await apiFetch('/api/admin/orders/${o['_id']}/remove-item',
                  method: 'PATCH', data: {'itemId': line['_id']});
              break;
            }
          }
        }
      } catch (e) {
        _toast(_err(e, 'Could not remove item from Live Orders'), error: true);
        return;
      }
    }
    final next = [for (var i = 0; i < food.length; i++) if (i != index) food[i]];
    try {
      await apiFetch('/api/games/session/${session['_id']}/food-items', method: 'PATCH', data: {'foodItems': next});
      _patchSession('${session['_id']}', {'foodItems': next});
      LiveEvents.requestOrdersRefetch();
      _toast('Item removed');
    } catch (_) {
      _toast('Failed to update food items', error: true);
    }
  }

  // ── Billing ──────────────────────────────────────────────────────────────
  Future<void> _openBill(Map<String, dynamic> session) async {
    final endPreview = DateTime.now();
    final foodPaid = ValueNotifier<bool>(false);
    // Food order(s) already settled in Live Orders → don't charge food again.
    () async {
      final ids = await _linkedIdsOf(session);
      if (ids.isEmpty) return;
      final live = await _liveOrders();
      if (live == null) return;
      final liveIds = live.whereType<Map>().map((x) => '${x['_id']}').toSet();
      if (ids.every((id) => !liveIds.contains(id))) foodPaid.value = true;
    }();

    final result = await showDialog<_BillResult>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => _BillDialog(session: session, endPreview: endPreview, foodPaid: foodPaid),
    );
    if (result == null || !mounted) return;
    if (result.payLater) {
      await _openPayLater(session, result);
    } else {
      await _confirmEnd(session, result);
    }
  }

  Future<void> _confirmEnd(Map<String, dynamic> session, _BillResult r) async {
    final sid = '${session['_id']}';
    try {
      await apiFetch('/api/games/session/$sid/end',
          method: 'PATCH', data: {'foodItems': r.foodItems, 'paymentMethod': r.method});
      // Settle the food order(s) in Live Orders with the same payment method.
      try {
        final live = await _liveOrders() ?? const [];
        final linked = findSessionOrders(session, live, await _linkedIdsOf(session));
        for (final o in linked) {
          // Backend only allows READY → SERVED; others settle by collect-payment.
          if (o['status'] == 'READY') {
            await apiFetch('/api/admin/orders/${o['_id']}/status', method: 'PATCH', data: {'status': 'SERVED'});
          }
          await apiFetch('/api/admin/orders/collect-payment', method: 'PATCH', data: {
            'orderId': o['_id'],
            'paymentMethod': r.method,
            'discountType': 'NONE',
            'discountValue': 0,
          });
        }
        await _forgetFoodOrders(sid);
        if (linked.isNotEmpty) LiveEvents.requestOrdersRefetch();
      } catch (e) {
        debugPrint('Live Orders sync failed: $e');
        _toast('Game bill closed, but food order not settled in Live Orders — please settle it there',
            error: true, seconds: 5);
      }
      _loadAll();
      _toast('Bill closed · ₹${r.grandTotal.toStringAsFixed(2)} · ${r.method}', seconds: 5);
    } catch (e) {
      _toast(_err(e, 'Failed to end session'), error: true);
    }
  }

  Future<void> _openPayLater(Map<String, dynamic> session, _BillResult r) async {
    // Existing pay-later names (Live Orders pay-later + earlier game pay-laters).
    var names = <String>[];
    try {
      final d = await apiFetch('/api/admin/orders/pay-later');
      final orders = d is Map && d['orders'] is List ? d['orders'] as List : const [];
      names = orders.whereType<Map>().map((o) => '${o['customerName'] ?? ''}').toList();
    } catch (_) {}
    names = {
      for (final n in [...names, ..._sessions.map((s) => '${s['payLaterName'] ?? ''}')])
        if (n.trim().isNotEmpty) n.trim()
    }.toList();
    if (!mounted) return;

    final pl = await showDialog<_PayLaterResult>(
      context: context,
      barrierColor: _navy.withValues(alpha: 0.5),
      builder: (_) => _PayLaterDialog(grandTotal: r.grandTotal, existingNames: names),
    );
    if (pl == null || !mounted) return;
    try {
      await apiFetch('/api/games/session/${session['_id']}/end', method: 'PATCH', data: {
        'foodItems': r.foodItems,
        'payLater': true,
        'payLaterName': pl.customerName,
        'paidNow': pl.paidNow,
        'remaining': pl.remaining,
      });
      _loadAll();
      _toast(
        pl.paidNow > 0
            ? '₹${_money(pl.paidNow)} collected · ₹${_money(pl.remaining)} pending for ${pl.customerName}'
            : '₹${r.grandTotal.toStringAsFixed(0)} — Pay Later saved for ${pl.customerName}',
        seconds: 5,
      );
    } catch (e) {
      _toast(_err(e, 'Failed to save pay later'), error: true);
    }
  }

  Future<bool> _confirm(String msg) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(msg),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('OK')),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _cancelSession(String id) async {
    if (!await _confirm('Cancel this session? No charge will apply.')) return;
    try {
      await apiFetch('/api/games/session/$id/cancel', method: 'DELETE');
      _loadAll();
      _toast('Session cancelled');
    } catch (e) {
      _toast(_err(e, 'Failed'), error: true);
    }
  }

  // ── Catalog ──────────────────────────────────────────────────────────────
  Future<void> _showAddGame() async {
    final added = await showDialog<bool>(context: context, builder: (_) => const _AddGameDialog());
    if (added == true) {
      _loadAll();
      _toast('Game added');
    }
  }

  Future<void> _saveEditGame() async {
    try {
      await apiFetch('/api/games/$_editingId',
          method: 'PATCH', data: {'name': _editName.text, 'ratePerMinute': _num(_editRate.text)});
      setState(() => _editingId = null);
      _loadAll();
      _toast('Game updated');
    } catch (e) {
      _toast(_err(e, 'Failed'), error: true);
    }
  }

  Future<void> _deleteGame(String id) async {
    if (!await _confirm('Delete this game?')) return;
    try {
      await apiFetch('/api/games/$id', method: 'DELETE');
      _loadAll();
      _toast('Game deleted');
    } catch (e) {
      _toast(_err(e, 'Failed'), error: true);
    }
  }

  Future<void> _startSession(Map<String, dynamic> game) async {
    final label = await showDialog<String>(context: context, builder: (_) => _StartSessionDialog(game: game));
    if (label == null) return;
    try {
      await apiFetch('/api/games/session/start', method: 'POST', data: {'gameItemId': game['_id'], 'label': label});
      _loadAll();
      _toast('${game['name']} started!');
    } catch (e) {
      _toast(_err(e, 'Failed to start'), error: true);
    }
  }

  // ── UI ───────────────────────────────────────────────────────────────────
  TextStyle _cap({Color color = _slate400, double size = 10}) => TextStyle(
      fontSize: size.sp, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: color);

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const ColoredBox(
        color: Color(0xFFFDFCF6),
        child: Center(child: CircularProgressIndicator(color: _orange)),
      );
    }
    final active = _sessions.where((s) => s['status'] == 'active').toList();
    final ended = _sessions.where((s) => s['status'] == 'ended').toList();

    return ColoredBox(
      color: _slate50,
      child: Column(
        children: [
          _header(active.length),
          Expanded(
            child: RefreshIndicator(
              color: _orange,
              onRefresh: () => _loadAll(),
              child: ListView(
                padding: EdgeInsets.fromLTRB(16.w, 20.h, 16.w, 32.h),
                children: [
                  if (active.isNotEmpty) ...[
                    _sectionTitle(LucideIcons.timer, 'Live sessions', _orange),
                    _grid(active.map(_liveCard).toList(), wideCols: 2),
                    SizedBox(height: 28.h),
                  ],
                  _sectionTitle(LucideIcons.gamepad2, 'Game catalog', _slate400),
                  _catalog(),
                  if (ended.isNotEmpty) ...[
                    SizedBox(height: 28.h),
                    _history(ended),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(int liveCount) {
    return Container(
      color: Colors.white,
      padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
      child: Row(
        children: [
          Container(
            padding: EdgeInsets.all(9.r),
            decoration: BoxDecoration(color: _orange, borderRadius: BorderRadius.circular(12.r)),
            child: Icon(LucideIcons.gamepad2, color: Colors.white, size: 20.r),
          ),
          SizedBox(width: 12.w),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('GAMES', style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w900, color: _navy)),
                Text('TIMED BILLING', style: _cap()),
              ],
            ),
          ),
          if (liveCount > 0)
            Container(
              margin: EdgeInsets.only(right: 8.w),
              padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 6.h),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(12.r),
                border: Border.all(color: const Color(0xFFFFEDD5)),
              ),
              child: Text('$liveCount LIVE', style: _cap(color: _orange)),
            ),
          if (_isOwner)
            _darkButton(LucideIcons.plus, 'Add game', _showAddGame),
        ],
      ),
    );
  }

  Widget _darkButton(IconData icon, String label, VoidCallback onTap) => Material(
        color: _navy,
        borderRadius: BorderRadius.circular(12.r),
        child: InkWell(
          borderRadius: BorderRadius.circular(12.r),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 10.h),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 14.r, color: Colors.white),
              SizedBox(width: 6.w),
              Text(label.toUpperCase(), style: _cap(color: Colors.white)),
            ]),
          ),
        ),
      );

  Widget _sectionTitle(IconData icon, String text, Color color) => Padding(
        padding: EdgeInsets.only(bottom: 12.h),
        child: Row(children: [
          Icon(icon, size: 13.r, color: color),
          SizedBox(width: 6.w),
          Text(text.toUpperCase(), style: _cap(color: color)),
        ]),
      );

  Widget _grid(List<Widget> children, {int wideCols = 2, int xlCols = 2}) {
    return LayoutBuilder(builder: (ctx, c) {
      final w = c.maxWidth;
      final cols = w >= 1100 ? xlCols : (w >= 600 ? wideCols : 1);
      final gap = 14.w;
      final itemW = (w - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: 14.h,
        children: [for (final ch in children) SizedBox(width: itemW, child: ch)],
      );
    });
  }

  BoxDecoration _cardDeco({Color border = _slate100, double width = 1}) => BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18.r),
        border: Border.all(color: border, width: width),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 6)],
      );

  Widget _liveCard(Map<String, dynamic> s) {
    final food = ((s['foodItems'] as List?) ?? const []).whereType<Map>().toList();
    final foodCount = foodCountOf(food);
    final gi = s['gameItem'] is Map ? s['gameItem'] as Map : const {};
    final start = DateTime.tryParse('${s['startTime']}') ?? DateTime.now();
    return Container(
      padding: EdgeInsets.all(16.r),
      decoration: _cardDeco(border: const Color(0xFFFFEDD5), width: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${gi['name'] ?? ''}'.toUpperCase(),
                      style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, color: _navy)),
                  if ('${s['label'] ?? ''}'.isNotEmpty)
                    Text('${s['label']}',
                        style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: _slate400)),
                  Text('₹${_money(s['ratePerMinute'])}/min',
                      style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.bold, color: const Color(0xFFCBD5E1))),
                ]),
              ),
              _LiveTimer(start: start, ratePerMinute: _num(s['ratePerMinute'])),
            ],
          ),
          if (food.isNotEmpty) ...[
            SizedBox(height: 10.h),
            Container(
              padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
              decoration: BoxDecoration(color: _slate50, borderRadius: BorderRadius.circular(12.r)),
              child: Row(
                children: [
                  Icon(LucideIcons.utensilsCrossed, size: 12.r, color: _slate400),
                  SizedBox(width: 8.w),
                  Expanded(
                    child: Wrap(
                      spacing: 6.w,
                      runSpacing: 6.h,
                      children: [
                        for (var i = 0; i < food.length; i++)
                          Container(
                            padding: EdgeInsets.only(left: 8.w, right: 2.w, top: 2.h, bottom: 2.h),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(8.r),
                              border: Border.all(color: _slate100),
                            ),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Text('${food[i]['name']} ×${food[i]['qty']}',
                                  style: TextStyle(
                                      fontSize: 10.sp, fontWeight: FontWeight.bold, color: const Color(0xFF64748B))),
                              if (!_viewOnly) InkWell(
                                onTap: () => _removeFoodItem(s, i),
                                customBorder: const CircleBorder(),
                                child: Tooltip(
                                  message: 'Remove (also from Live Orders)',
                                  child: Padding(
                                    padding: EdgeInsets.all(3.r),
                                    child: Icon(LucideIcons.x, size: 11.r, color: Colors.red.shade400),
                                  ),
                                ),
                              ),
                            ]),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(width: 6.w),
                  Text('₹${foodTotalOf(food).toStringAsFixed(2)}',
                      style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: const Color(0xFF475569))),
                ],
              ),
            ),
          ],
          SizedBox(height: 10.h),
          Row(
            children: [
              if (!_viewOnly) _pillButton(
                icon: LucideIcons.utensilsCrossed,
                label: foodCount > 0 ? 'Food ($foodCount)' : '+ Food',
                bg: const Color(0xFFFFF7ED),
                fg: _orange,
                border: const Color(0xFFFFEDD5),
                onTap: () => _openFoodPicker(s),
              ),
              SizedBox(width: 8.w),
              Expanded(
                child: _pillButton(
                  icon: LucideIcons.square,
                  label: 'End & bill',
                  bg: _navy,
                  fg: Colors.white,
                  onTap: () => _openBill(s),
                ),
              ),
              SizedBox(width: 8.w),
              _pillButton(
                icon: LucideIcons.x,
                label: '',
                bg: _slate50,
                fg: _slate400,
                onTap: () => _cancelSession('${s['_id']}'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pillButton({
    required IconData icon,
    required String label,
    required Color bg,
    required Color fg,
    Color? border,
    VoidCallback? onTap,
  }) {
    return Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(12.r),
        child: InkWell(
          borderRadius: BorderRadius.circular(12.r),
          onTap: onTap,
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
            decoration: border == null
                ? null
                : BoxDecoration(borderRadius: BorderRadius.circular(12.r), border: Border.all(color: border)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 12.r, color: fg),
                if (label.isNotEmpty) ...[
                  SizedBox(width: 6.w),
                  Flexible(
                    child: Text(label.toUpperCase(),
                        overflow: TextOverflow.ellipsis, style: _cap(color: fg, size: 9)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _catalog() {
    if (_games.isEmpty) {
      return Container(
        padding: EdgeInsets.all(36.r),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18.r),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Column(children: [
          Icon(LucideIcons.gamepad2, size: 32.r, color: const Color(0xFFE2E8F0)),
          SizedBox(height: 10.h),
          Text('NO GAMES YET', style: _cap(color: const Color(0xFFCBD5E1), size: 11)),
          if (_isOwner) ...[
            SizedBox(height: 14.h),
            _darkButton(LucideIcons.plus, 'Add first game', _showAddGame),
          ],
        ]),
      );
    }
    return _grid(_games.map(_gameCard).toList(), wideCols: 2, xlCols: 3);
  }

  Widget _gameCard(Map<String, dynamic> g) {
    final editing = _editingId == '${g['_id']}';
    final available = g['isAvailable'] == true; // website: disabled={!g.isAvailable}
    final underline = UnderlineInputBorder(borderSide: BorderSide(color: _orange, width: 2.w));
    return Container(
      padding: EdgeInsets.all(16.r),
      decoration: _cardDeco(),
      child: editing
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: _editName,
                autofocus: true,
                style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, color: _navy),
                decoration: InputDecoration(isDense: true, enabledBorder: underline, focusedBorder: underline),
              ),
              SizedBox(height: 8.h),
              Row(children: [
                Text('₹', style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w900)),
                SizedBox(
                  width: 80.w,
                  child: TextField(
                    controller: _editRate,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w900, color: _navy),
                    decoration: InputDecoration(isDense: true, enabledBorder: underline, focusedBorder: underline),
                  ),
                ),
                Text(' /min', style: TextStyle(fontSize: 10.sp, color: _slate400, fontWeight: FontWeight.bold)),
              ]),
              SizedBox(height: 10.h),
              Row(children: [
                Expanded(
                  child: _pillButton(
                      icon: LucideIcons.check,
                      label: 'Save',
                      bg: Colors.green,
                      fg: Colors.white,
                      onTap: _saveEditGame),
                ),
                SizedBox(width: 8.w),
                _pillButton(
                    icon: LucideIcons.x,
                    label: '',
                    bg: _slate100,
                    fg: _slate400,
                    onTap: () => setState(() => _editingId = null)),
              ]),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${g['name'] ?? ''}'.toUpperCase(),
                        style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, color: _navy)),
                    if ('${g['description'] ?? ''}'.isNotEmpty)
                      Text('${g['description']}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 9.sp, color: _slate400, fontWeight: FontWeight.w500)),
                  ]),
                ),
                SizedBox(width: 8.w),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text('₹${_money(g['ratePerMinute'])}',
                      style: TextStyle(fontSize: 16.sp, fontWeight: FontWeight.w900, color: _navy)),
                  Text('/min', style: TextStyle(fontSize: 9.sp, color: _slate400, fontWeight: FontWeight.bold)),
                ]),
              ]),
              SizedBox(height: 10.h),
              _pillButton(
                icon: LucideIcons.play,
                label: available ? 'Start session' : 'Unavailable',
                bg: _orange,
                fg: Colors.white,
                onTap: available ? () => _startSession(g) : null,
              ),
              if (_isOwner) ...[
                SizedBox(height: 8.h),
                Row(children: [
                  Expanded(
                    child: _pillButton(
                      icon: LucideIcons.pencil,
                      label: 'Edit',
                      bg: _slate50,
                      fg: const Color(0xFF64748B),
                      onTap: () => setState(() {
                        _editingId = '${g['_id']}';
                        _editName.text = '${g['name'] ?? ''}';
                        _editRate.text = _money(g['ratePerMinute']);
                      }),
                    ),
                  ),
                  SizedBox(width: 8.w),
                  Expanded(
                    child: _pillButton(
                      icon: LucideIcons.trash2,
                      label: 'Delete',
                      bg: const Color(0xFFFEF2F2),
                      fg: Colors.red.shade400,
                      onTap: () => _deleteGame('${g['_id']}'),
                    ),
                  ),
                ]),
              ],
            ]),
    );
  }

  Widget _history(List<Map<String, dynamic>> ended) {
    final filtered = filterGameHistory(ended,
        search: _historySearch.text, game: _gameFilter, food: _foodFilter);
    final gameIncome = _foodFilter == 'game_income';
    final totalGame = filtered.fold<double>(0, (n, s) => n + _num(s['cost']));
    final totalFood = filtered.fold<double>(0, (n, s) => n + foodTotalOf(s['foodItems'] as List?));
    final grand = gameIncome ? totalGame : totalGame + totalFood;
    final gameNames = <String>{
      for (final s in ended)
        if (s['gameItem'] is Map && '${(s['gameItem'] as Map)['name'] ?? ''}'.isNotEmpty)
          '${(s['gameItem'] as Map)['name']}'
    }.toList();
    if (_gameFilter != 'all' && !gameNames.contains(_gameFilter)) gameNames.add(_gameFilter);
    final anyFilter = _historySearch.text.isNotEmpty ||
        _gameFilter != 'all' ||
        _foodFilter != 'all' ||
        _dateFilter != 'today';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _showHistory = !_showHistory),
          child: Padding(
            padding: EdgeInsets.only(bottom: 12.h),
            child: Row(children: [
              Icon(LucideIcons.receipt, size: 13.r, color: _slate400),
              SizedBox(width: 6.w),
              Text('SESSIONS (${ended.length})', style: _cap()),
              SizedBox(width: 6.w),
              Text(_showHistory ? '▲' : '▼', style: TextStyle(fontSize: 9.sp, color: _slate400)),
            ]),
          ),
        ),
        if (_showHistory)
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: _cardDeco(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Date pills
                Padding(
                  padding: EdgeInsets.fromLTRB(14.w, 14.h, 14.w, 10.h),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('DATE RANGE', style: _cap(size: 9)),
                    SizedBox(height: 8.h),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: [
                        for (final (v, l) in const [
                          ('today', 'Today'),
                          ('yesterday', 'Yesterday'),
                          ('week', '7 days'),
                          ('month', '30 days'),
                          ('all', 'All time'),
                        ])
                          Padding(
                            padding: EdgeInsets.only(right: 8.w),
                            child: _chip(l, _dateFilter == v, () {
                              setState(() => _dateFilter = v);
                              _loadAll(v);
                            }),
                          ),
                      ]),
                    ),
                  ]),
                ),
                const Divider(height: 1, color: _slate50),
                // Search + dropdowns
                Padding(
                  padding: EdgeInsets.all(14.r),
                  child: Column(children: [
                    TextField(
                      controller: _historySearch,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Search customer name...',
                        prefixIcon: Icon(LucideIcons.search, size: 14.r, color: const Color(0xFFCBD5E1)),
                        suffixIcon: _historySearch.text.isEmpty
                            ? null
                            : IconButton(
                                icon: Icon(LucideIcons.x, size: 14.r, color: const Color(0xFFCBD5E1)),
                                onPressed: () => setState(() => _historySearch.clear()),
                              ),
                        filled: true,
                        fillColor: _slate50,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16.r), borderSide: const BorderSide(color: _slate100)),
                        enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16.r), borderSide: const BorderSide(color: _slate100)),
                      ),
                    ),
                    SizedBox(height: 8.h),
                    Row(children: [
                      Expanded(
                        child: _dropdown(_gameFilter, {
                          'all': 'All games',
                          for (final n in gameNames) n: n,
                        }, (v) => setState(() => _gameFilter = v)),
                      ),
                      SizedBox(width: 8.w),
                      Expanded(
                        child: _dropdown(_foodFilter, const {
                          'all': 'All orders',
                          'with_food': 'With food',
                          'no_food': 'Game only (no food)',
                          'game_income': 'Game income only',
                        }, (v) => setState(() => _foodFilter = v)),
                      ),
                      if (anyFilter) ...[
                        SizedBox(width: 8.w),
                        _pillButton(
                          icon: LucideIcons.x,
                          label: '',
                          bg: const Color(0xFFFEF2F2),
                          fg: Colors.red.shade400,
                          onTap: () {
                            final reload = _dateFilter != 'today';
                            setState(() {
                              _historySearch.clear();
                              _gameFilter = 'all';
                              _foodFilter = 'all';
                              _dateFilter = 'today';
                            });
                            if (reload) _loadAll('today');
                          },
                        ),
                      ],
                    ]),
                  ]),
                ),
                const Divider(height: 1, color: _slate100),
                // Summary strip
                Container(
                  color: _slate50.withValues(alpha: 0.3),
                  child: IntrinsicHeight(
                    child: Row(children: [
                      _summary('Sessions', '${filtered.length}', _navy, _slate400),
                      const VerticalDivider(width: 1, color: _slate100),
                      _summary('Game', '₹${totalGame.toStringAsFixed(0)}', _navy, _slate400),
                      const VerticalDivider(width: 1, color: _slate100),
                      _summary(gameIncome ? 'Game income' : 'Total', '₹${grand.toStringAsFixed(0)}', _orange, _orange),
                    ]),
                  ),
                ),
                const Divider(height: 1, color: _slate100),
                if (filtered.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 40.h),
                    child: Center(child: Text('NO SESSIONS MATCH FILTERS', style: _cap(color: const Color(0xFFCBD5E1)))),
                  )
                else
                  for (var i = 0; i < filtered.length; i++) ...[
                    if (i > 0) const Divider(height: 1, color: _slate50),
                    _historyRow(filtered[i], gameIncome),
                  ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _summary(String label, String value, Color valueColor, Color labelColor) => Expanded(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 14.h, horizontal: 6.w),
          child: Column(children: [
            Text(label.toUpperCase(), style: _cap(color: labelColor, size: 8)),
            SizedBox(height: 4.h),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value, style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w900, color: valueColor)),
            ),
          ]),
        ),
      );

  Widget _historyRow(Map s, bool gameIncome) {
    final food = (s['foodItems'] as List?) ?? const [];
    final foodTotal = foodTotalOf(food);
    final cost = _num(s['cost']);
    final total = gameIncome ? cost : cost + foodTotal;
    final end = DateTime.tryParse('${s['endTime'] ?? ''}')?.toLocal();
    String endedAt = '—';
    if (end != null) {
      final h = end.hour % 12 == 0 ? 12 : end.hour % 12;
      endedAt =
          '${h.toString().padLeft(2, '0')}:${end.minute.toString().padLeft(2, '0')} ${end.hour >= 12 ? 'pm' : 'am'}';
    }
    final gi = s['gameItem'] is Map ? s['gameItem'] as Map : const {};
    final meta = TextStyle(fontSize: 9.sp, fontWeight: FontWeight.bold, color: _slate400);
    final dot = Text(' · ', style: meta.copyWith(color: const Color(0xFFCBD5E1)));
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 14.h),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8.w, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${gi['name'] ?? ''}'.toUpperCase(),
                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: _navy)),
              if (food.isNotEmpty)
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 6.w, vertical: 2.h),
                  decoration: BoxDecoration(color: const Color(0xFFFFF7ED), borderRadius: BorderRadius.circular(8.r)),
                  child: Text('+ FOOD', style: _cap(color: _orange, size: 8)),
                ),
            ]),
            SizedBox(height: 2.h),
            Text('${(s['label'] ?? '').toString().isEmpty ? 'Guest' : s['label']}',
                style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.bold, color: const Color(0xFF64748B))),
            SizedBox(height: 4.h),
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${s['durationMinutes'] ?? 0} min', style: meta),
              dot,
              Text('Game ₹${_money(s['cost'])}', style: meta),
              if (foodTotal > 0 && !gameIncome) ...[dot, Text('Food ₹${foodTotal.toStringAsFixed(0)}', style: meta)],
              dot,
              Text(endedAt, style: meta),
            ]),
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('₹${total.toStringAsFixed(0)}',
              style: TextStyle(fontSize: 16.sp, fontWeight: FontWeight.w900, color: _orange)),
          if (s['payLater'] == true)
            Container(
              margin: EdgeInsets.only(top: 2.h),
              padding: EdgeInsets.symmetric(horizontal: 6.w, vertical: 2.h),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(8.r),
                border: Border.all(color: const Color(0xFFFEF3C7)),
              ),
              child: Text('PAY LATER', style: _cap(color: const Color(0xFFD97706), size: 8)),
            ),
        ]),
      ]),
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 8.h),
          decoration: BoxDecoration(
            color: on ? _navy : _slate50,
            borderRadius: BorderRadius.circular(12.r),
            border: on ? null : Border.all(color: _slate100),
          ),
          child: Text(label.toUpperCase(), style: _cap(color: on ? Colors.white : _slate400, size: 9)),
        ),
      );

  Widget _dropdown(String value, Map<String, String> options, ValueChanged<String> onChanged) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 10.w),
      decoration: BoxDecoration(
        color: _slate50,
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: _slate100),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: options.containsKey(value) ? value : options.keys.first,
          isExpanded: true,
          style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: _navy),
          items: [
            for (final e in options.entries)
              DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) => v == null ? null : onChanged(v),
        ),
      ),
    );
  }
}

// ─── Live timer ──────────────────────────────────────────────────────────────
class _LiveTimer extends StatefulWidget {
  final DateTime start;
  final double ratePerMinute;
  const _LiveTimer({required this.start, required this.ratePerMinute});

  @override
  State<_LiveTimer> createState() => _LiveTimerState();
}

class _LiveTimerState extends State<_LiveTimer> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = DateTime.now().difference(widget.start);
    final mins = (elapsed.inMilliseconds / 60000).ceil();
    final cost = (mins * widget.ratePerMinute).toStringAsFixed(2);
    return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Text(gameTimerText(elapsed),
          style: TextStyle(
              fontSize: 18.sp, fontWeight: FontWeight.w900, color: _orange, fontFamily: 'monospace')),
      Text('₹$cost RUNNING',
          style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: _slate400, letterSpacing: 1.2)),
    ]);
  }
}

// ─── Bill dialog ─────────────────────────────────────────────────────────────
class _BillResult {
  final bool payLater;
  final String method;
  final int durationMins;
  final double gameCost;
  final List foodItems;
  final double grandTotal;
  const _BillResult({
    required this.payLater,
    required this.method,
    required this.durationMins,
    required this.gameCost,
    required this.foodItems,
    required this.grandTotal,
  });
}

class _BillDialog extends StatefulWidget {
  final Map<String, dynamic> session;
  final DateTime endPreview;
  final ValueNotifier<bool> foodPaid;
  const _BillDialog({required this.session, required this.endPreview, required this.foodPaid});

  @override
  State<_BillDialog> createState() => _BillDialogState();
}

class _BillDialogState extends State<_BillDialog> {
  String _method = 'CASH';

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final start = DateTime.tryParse('${s['startTime']}') ?? widget.endPreview;
    final mins = gameBillMinutes(start, widget.endPreview);
    final cost = gameCost(mins, s['ratePerMinute']);
    final food = ((s['foodItems'] as List?) ?? const []).whereType<Map>().toList();
    final foodTotal = foodTotalOf(food);
    final gi = s['gameItem'] is Map ? s['gameItem'] as Map : const {};
    final cap = TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: _slate400);

    return ValueListenableBuilder<bool>(
      valueListenable: widget.foodPaid,
      builder: (context, foodPaid, _) {
        final grand = cost + (foodPaid ? 0 : foodTotal);
        _BillResult result(bool payLater) => _BillResult(
              payLater: payLater,
              method: _method,
              durationMins: mins,
              gameCost: cost,
              foodItems: food,
              grandTotal: grand,
            );
        return Dialog(
          insetPadding: EdgeInsets.all(16.r),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24.r)),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 512),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    color: _navy,
                    padding: EdgeInsets.symmetric(horizontal: 24.w, vertical: 20.h),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('FINAL BILL', style: cap),
                          SizedBox(height: 4.h),
                          Text('${(s['label'] ?? '').toString().isEmpty ? 'Guest' : s['label']}'.toUpperCase(),
                              style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w900, color: Colors.white)),
                          Text('${gi['name'] ?? ''}',
                              style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.bold, color: _slate400)),
                        ]),
                      ),
                      Container(
                        padding: EdgeInsets.all(10.r),
                        decoration: BoxDecoration(color: _orange, borderRadius: BorderRadius.circular(14.r)),
                        child: Icon(LucideIcons.receipt, color: Colors.white, size: 22.r),
                      ),
                    ]),
                  ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(24.w, 18.h, 24.w, 8.h),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Container(
                        padding: EdgeInsets.symmetric(vertical: 10.h),
                        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: _slate100))),
                        child: Row(children: [
                          _iconBox(LucideIcons.gamepad2, const Color(0xFFFFF7ED), _orange),
                          SizedBox(width: 10.w),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('${gi['name'] ?? ''}'.toUpperCase(),
                                  style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, color: _navy)),
                              Text('$mins min × ₹${_money(s['ratePerMinute'])}/min',
                                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: _slate400)),
                            ]),
                          ),
                          Text('₹${cost.toStringAsFixed(2)}',
                              style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w900, color: _navy)),
                        ]),
                      ),
                      if (food.isNotEmpty) ...[
                        SizedBox(height: 14.h),
                        Row(children: [
                          Icon(LucideIcons.utensilsCrossed, size: 10.r, color: _slate400),
                          SizedBox(width: 6.w),
                          Flexible(
                            child: Text(
                                'FOOD ITEMS${foodPaid ? ' · ALREADY PAID IN LIVE ORDERS' : ''}',
                                style: cap),
                          ),
                        ]),
                        for (final fi in food)
                          Padding(
                            padding: EdgeInsets.only(top: 10.h),
                            child: Row(children: [
                              _iconBox(LucideIcons.utensilsCrossed, _slate50, const Color(0xFFCBD5E1)),
                              SizedBox(width: 10.w),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text('${fi['name'] ?? ''}'.toUpperCase(),
                                      style: TextStyle(
                                          fontSize: 12.sp, fontWeight: FontWeight.bold, color: const Color(0xFF334155))),
                                  Text('₹${_money(fi['price'])} × ${fi['qty']}',
                                      style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: _slate400)),
                                ]),
                              ),
                              Text('₹${(_num(fi['price']) * _num(fi['qty'])).toStringAsFixed(2)}',
                                  style: TextStyle(
                                      fontSize: 14.sp, fontWeight: FontWeight.w900, color: const Color(0xFF334155))),
                            ]),
                          ),
                      ],
                      SizedBox(height: 16.h),
                      Container(
                        padding: EdgeInsets.symmetric(horizontal: 18.w, vertical: 14.h),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF7ED),
                          borderRadius: BorderRadius.circular(16.r),
                          border: Border.all(color: const Color(0xFFFFEDD5)),
                        ),
                        child: Row(children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('GRAND TOTAL', style: cap.copyWith(fontSize: 10.sp)),
                              if (food.isNotEmpty)
                                Text(
                                  foodPaid
                                      ? 'Game ₹${cost.toStringAsFixed(2)} (food ₹${foodTotal.toStringAsFixed(2)} already paid)'
                                      : 'Game ₹${cost.toStringAsFixed(2)} + Food ₹${foodTotal.toStringAsFixed(2)}',
                                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: _slate400),
                                ),
                            ]),
                          ),
                          Text('₹${grand.toStringAsFixed(2)}',
                              style: TextStyle(fontSize: 28.sp, fontWeight: FontWeight.w900, color: _orange)),
                        ]),
                      ),
                      SizedBox(height: 16.h),
                      Text('PAYMENT METHOD', style: cap),
                      SizedBox(height: 8.h),
                      Row(children: [
                        for (final (k, l) in const [('CASH', 'Cash'), ('UPI', 'UPI'), ('CARD', 'Card')]) ...[
                          if (k != 'CASH') SizedBox(width: 8.w),
                          Expanded(
                            child: GestureDetector(
                              onTap: () => setState(() => _method = k),
                              child: Container(
                                padding: EdgeInsets.symmetric(vertical: 12.h),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _method == k ? const Color(0xFFFFF7ED) : _slate50,
                                  borderRadius: BorderRadius.circular(16.r),
                                  border: Border.all(color: _method == k ? _orange : _slate100, width: 2),
                                ),
                                child: Text(l.toUpperCase(),
                                    style: cap.copyWith(
                                        fontSize: 10.sp,
                                        color: _method == k ? _orange : const Color(0xFF64748B))),
                              ),
                            ),
                          ),
                        ],
                      ]),
                    ]),
                  ),
                  Padding(
                    padding: EdgeInsets.fromLTRB(24.w, 8.h, 24.w, 24.h),
                    child: Column(children: [
                      Row(children: [
                        Expanded(
                          child: _bigButton('Back', _slate100, const Color(0xFF64748B), () => Navigator.pop(context)),
                        ),
                        SizedBox(width: 10.w),
                        Expanded(
                          child: _bigButton('Settle · $_method', _orange, Colors.white,
                              () => Navigator.pop(context, result(false))),
                        ),
                      ]),
                      SizedBox(height: 10.h),
                      GestureDetector(
                        onTap: () => Navigator.pop(context, result(true)),
                        child: Container(
                          padding: EdgeInsets.symmetric(vertical: 12.h),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFFBEB),
                            borderRadius: BorderRadius.circular(16.r),
                            border: Border.all(color: const Color(0xFFFDE68A)),
                          ),
                          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                            Icon(LucideIcons.circleAlert, size: 13.r, color: const Color(0xFFD97706)),
                            SizedBox(width: 6.w),
                            Text('PAY LATER — ₹${grand.toStringAsFixed(0)} PENDING',
                                style: cap.copyWith(fontSize: 10.sp, color: const Color(0xFFD97706))),
                          ]),
                        ),
                      ),
                    ]),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _iconBox(IconData icon, Color bg, Color fg) => Container(
        width: 32.r,
        height: 32.r,
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10.r)),
        child: Icon(icon, size: 14.r, color: fg),
      );
}

Widget _bigButton(String label, Color bg, Color fg, VoidCallback? onTap) => Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(16.r),
        child: InkWell(
          borderRadius: BorderRadius.circular(16.r),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 15.h),
            child: Center(
              child: Text(label.toUpperCase(),
                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: fg)),
            ),
          ),
        ),
      ),
    );

// ─── Pay later dialog ────────────────────────────────────────────────────────
class _PayLaterResult {
  final String customerName;
  final double paidNow;
  final double remaining;
  const _PayLaterResult(this.customerName, this.paidNow, this.remaining);
}

class _PayLaterDialog extends StatefulWidget {
  final double grandTotal;
  final List<String> existingNames;
  const _PayLaterDialog({required this.grandTotal, required this.existingNames});

  @override
  State<_PayLaterDialog> createState() => _PayLaterDialogState();
}

class _PayLaterDialogState extends State<_PayLaterDialog> {
  final _name = TextEditingController();
  final _paid = TextEditingController();
  final _nameFocus = FocusNode();
  bool _partial = false;
  bool _showSuggestions = false;

  @override
  void initState() {
    super.initState();
    _nameFocus.addListener(() {
      if (!_nameFocus.hasFocus) {
        Future.delayed(const Duration(milliseconds: 150), () {
          if (mounted) setState(() => _showSuggestions = false);
        });
      } else {
        setState(() => _showSuggestions = true);
      }
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _paid.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  double? get _remaining => payLaterRemaining(widget.grandTotal, _paid.text);

  bool get _canConfirm {
    if (_name.text.trim().isEmpty) return false;
    final p = double.tryParse(_paid.text);
    if (_partial && _paid.text.isNotEmpty && p != null && p >= widget.grandTotal) return false;
    return true;
  }

  void _confirm() {
    if (!_canConfirm) return;
    final p = double.tryParse(_paid.text) ?? 0;
    final usePartial = _partial && _paid.text.isNotEmpty;
    Navigator.pop(
      context,
      _PayLaterResult(
        _name.text.trim(),
        usePartial ? p : 0,
        usePartial ? (_remaining ?? widget.grandTotal) : widget.grandTotal,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const amber = Color(0xFFF59E0B);
    final suggestions = _showSuggestions ? payLaterSuggestions(widget.existingNames, _name.text) : <String>[];
    final paid = double.tryParse(_paid.text) ?? 0;
    InputDecoration deco(String hint) => InputDecoration(
          hintText: hint,
          filled: true,
          fillColor: _slate50,
          contentPadding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 16.h),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24.r), borderSide: const BorderSide(color: _slate100, width: 2)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24.r), borderSide: const BorderSide(color: _slate100, width: 2)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(24.r), borderSide: const BorderSide(color: amber, width: 2)),
        );

    return Dialog(
      insetPadding: EdgeInsets.all(16.r),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(36.r)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 384),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(26.r),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Container(
                  width: 40.r,
                  height: 40.r,
                  decoration:
                      BoxDecoration(color: const Color(0xFFFFFBEB), borderRadius: BorderRadius.circular(14.r)),
                  child: Icon(LucideIcons.circleAlert, size: 20.r, color: amber),
                ),
                SizedBox(width: 10.w),
                Text('PAY LATER', style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.w900, color: _navy)),
              ]),
              SizedBox(height: 6.h),
              Text('ENTER CUSTOMER NAME TO TRACK THIS SESSION',
                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: _slate400, letterSpacing: 1.2)),
              SizedBox(height: 18.h),
              TextField(
                controller: _name,
                focusNode: _nameFocus,
                autofocus: true,
                textAlign: TextAlign.center,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() => _showSuggestions = true),
                onSubmitted: (_) {
                  if (_name.text.trim().isNotEmpty && !_partial) _confirm();
                },
                style: TextStyle(fontSize: 17.sp, fontWeight: FontWeight.w900),
                decoration: deco('Customer name...'),
              ),
              if (suggestions.isNotEmpty)
                Container(
                  margin: EdgeInsets.only(top: 4.h),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16.r),
                    border: Border.all(color: const Color(0xFFFDE68A), width: 2),
                  ),
                  child: Column(children: [
                    for (final n in suggestions)
                      InkWell(
                        onTap: () => setState(() {
                          _name.text = n;
                          _showSuggestions = false;
                        }),
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 10.h),
                          child: Row(children: [
                            CircleAvatar(
                              radius: 12.r,
                              backgroundColor: const Color(0xFFFEF3C7),
                              child: Text(n[0].toUpperCase(),
                                  style: TextStyle(
                                      fontSize: 10.sp, fontWeight: FontWeight.w900, color: const Color(0xFFD97706))),
                            ),
                            SizedBox(width: 8.w),
                            Expanded(
                              child: Text(n,
                                  style: TextStyle(
                                      fontSize: 13.sp, fontWeight: FontWeight.bold, color: const Color(0xFF334155))),
                            ),
                            Text('EXISTING',
                                style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.w900, color: amber)),
                          ]),
                        ),
                      ),
                  ]),
                ),
              SizedBox(height: 14.h),
              GestureDetector(
                onTap: () => setState(() {
                  _partial = !_partial;
                  _paid.clear();
                }),
                child: Container(
                  padding: EdgeInsets.symmetric(vertical: 12.h),
                  decoration: BoxDecoration(
                    color: _partial ? const Color(0xFFFFFBEB) : _slate50,
                    borderRadius: BorderRadius.circular(16.r),
                    border: Border.all(color: _partial ? const Color(0xFFFCD34D) : _slate100, width: 2),
                  ),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(LucideIcons.indianRupee, size: 13.r, color: _partial ? const Color(0xFFD97706) : _slate400),
                    SizedBox(width: 6.w),
                    Text(
                      (_partial ? 'Partial payment ON' : 'Paid something now? (optional)').toUpperCase(),
                      style: TextStyle(
                          fontSize: 10.sp,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                          color: _partial ? const Color(0xFFD97706) : _slate400),
                    ),
                  ]),
                ),
              ),
              if (_partial) ...[
                SizedBox(height: 14.h),
                TextField(
                  controller: _paid,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  textAlign: TextAlign.center,
                  onChanged: (_) => setState(() {}),
                  style: TextStyle(fontSize: 19.sp, fontWeight: FontWeight.w900),
                  decoration: deco('Amount paid now...').copyWith(
                    prefixText: '₹ ',
                    prefixStyle: TextStyle(fontSize: 19.sp, fontWeight: FontWeight.w900, color: _slate400),
                  ),
                ),
                if (_paid.text.isNotEmpty && paid > 0) ...[
                  SizedBox(height: 12.h),
                  Container(
                    padding: EdgeInsets.all(14.r),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFBEB),
                      borderRadius: BorderRadius.circular(16.r),
                      border: Border.all(color: const Color(0xFFFEF3C7)),
                    ),
                    child: Column(children: [
                      _line('TOTAL BILL', '₹${widget.grandTotal.toStringAsFixed(0)}', const Color(0xFF64748B),
                          const Color(0xFF334155)),
                      SizedBox(height: 6.h),
                      _line('PAID NOW', '- ₹${_paid.text}', Colors.green.shade600, Colors.green.shade600),
                      Divider(color: const Color(0xFFFDE68A), height: 16.h),
                      _line('REMAINING', '₹${_money(_remaining ?? 0)}', const Color(0xFFD97706),
                          const Color(0xFFD97706),
                          big: true),
                    ]),
                  ),
                ],
              ],
              SizedBox(height: 16.h),
              Row(children: [
                Expanded(
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text('CANCEL',
                        style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900, color: _slate400)),
                  ),
                ),
                SizedBox(width: 12.w),
                Expanded(
                  child: _bigButton('Confirm', const Color(0xFFFBBF24), _navy, _canConfirm ? _confirm : null),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _line(String l, String v, Color lc, Color vc, {bool big = false}) => Row(children: [
        Expanded(child: Text(l, style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: lc))),
        Text(v, style: TextStyle(fontSize: (big ? 16 : 14).sp, fontWeight: FontWeight.w900, color: vc)),
      ]);
}

// ─── Add game dialog ─────────────────────────────────────────────────────────
class _AddGameDialog extends StatefulWidget {
  const _AddGameDialog();

  @override
  State<_AddGameDialog> createState() => _AddGameDialogState();
}

class _AddGameDialogState extends State<_AddGameDialog> {
  final _name = TextEditingController();
  final _rate = TextEditingController();
  final _desc = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _rate.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_name.text.trim().isEmpty || _rate.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: const Text('Name and rate required'), backgroundColor: Colors.red.shade700));
      return;
    }
    setState(() => _saving = true);
    try {
      await apiFetch('/api/games', method: 'POST', data: {
        'name': _name.text.trim(),
        'ratePerMinute': _num(_rate.text),
        'description': _desc.text,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e is ApiException && e.message.isNotEmpty ? e.message : 'Failed'),
          backgroundColor: Colors.red.shade700));
    }
  }

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: 'New game',
      onClose: () => Navigator.pop(context),
      children: [
        _field('Name', _name, 'e.g. Snooker Table 1', autofocus: true),
        _field('Rate per minute (₹)', _rate, '4', number: true),
        _field('Description (optional)', _desc, 'e.g. 6-ball pool, first floor'),
        SizedBox(height: 6.h),
        _bigButton(_saving ? 'Adding…' : 'Add game', _navy, Colors.white, _saving ? null : _create),
      ],
    );
  }
}

// ─── Start session dialog ────────────────────────────────────────────────────
class _StartSessionDialog extends StatefulWidget {
  final Map<String, dynamic> game;
  const _StartSessionDialog({required this.game});

  @override
  State<_StartSessionDialog> createState() => _StartSessionDialogState();
}

class _StartSessionDialogState extends State<_StartSessionDialog> {
  final _label = TextEditingController();

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.game;
    return _FormDialog(
      title: '${g['name'] ?? ''}',
      subtitle: '₹${_money(g['ratePerMinute'])} / minute',
      onClose: () => Navigator.pop(context),
      children: [
        _field('Customer / table label', _label, 'e.g. Gaurav or Table 3',
            autofocus: true, onSubmitted: (_) => Navigator.pop(context, _label.text)),
        Container(
          padding: EdgeInsets.all(14.r),
          decoration: BoxDecoration(color: const Color(0xFFFFF7ED), borderRadius: BorderRadius.circular(16.r)),
          child: Row(children: [
            Icon(LucideIcons.clock, size: 14.r, color: const Color(0xFFF97316)),
            SizedBox(width: 8.w),
            Expanded(
              child: Text('Timer starts immediately. Cost rounds up to next minute.',
                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: const Color(0xFFF97316))),
            ),
          ]),
        ),
        SizedBox(height: 16.h),
        Material(
          color: _orange,
          borderRadius: BorderRadius.circular(16.r),
          child: InkWell(
            borderRadius: BorderRadius.circular(16.r),
            onTap: () => Navigator.pop(context, _label.text),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 15.h),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(LucideIcons.play, size: 14.r, color: Colors.white),
                SizedBox(width: 8.w),
                Text('START TIMER',
                    style: TextStyle(
                        fontSize: 10.sp, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: Colors.white)),
              ]),
            ),
          ),
        ),
      ],
    );
  }
}

class _FormDialog extends StatelessWidget {
  final String title;
  final String? subtitle;
  final VoidCallback onClose;
  final List<Widget> children;
  const _FormDialog({required this.title, this.subtitle, required this.onClose, required this.children});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: EdgeInsets.all(16.r),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24.r)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 384),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(26.r),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title.toUpperCase(),
                        style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w900, color: _navy)),
                    if (subtitle != null)
                      Text(subtitle!,
                          style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: _slate400)),
                  ]),
                ),
                IconButton(onPressed: onClose, icon: Icon(LucideIcons.x, size: 20.r, color: _slate400)),
              ]),
              SizedBox(height: 14.h),
              ...children,
            ],
          ),
        ),
      ),
    );
  }
}

Widget _field(String label, TextEditingController c, String hint,
    {bool autofocus = false, bool number = false, ValueChanged<String>? onSubmitted}) {
  return Padding(
    padding: EdgeInsets.only(bottom: 14.h),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsets.only(left: 4.w, bottom: 6.h),
        child: Text(label.toUpperCase(),
            style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: _slate400)),
      ),
      TextField(
        controller: c,
        autofocus: autofocus,
        onSubmitted: onSubmitted,
        keyboardType: number ? const TextInputType.numberWithOptions(decimal: true) : TextInputType.text,
        style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold),
        decoration: InputDecoration(
          hintText: hint,
          isDense: true,
          filled: true,
          fillColor: _slate50,
          contentPadding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 14.h),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16.r), borderSide: const BorderSide(color: _slate100)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16.r), borderSide: const BorderSide(color: _slate100)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16.r), borderSide: const BorderSide(color: _orange)),
        ),
      ),
    ]),
  );
}
