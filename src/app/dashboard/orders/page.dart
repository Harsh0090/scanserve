import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../utils/apiClient.dart';
import '../../../utils/apiConfig.dart';
import '../../context/AuthContext.dart';
import '../../components/menu_modal_route.dart';
import '../../components/customer_details.dart';
import '../../components/edit_log_box.dart';
import '../../components/edit_served_order_modal.dart';
import '../../components/dyno_settings_card.dart';
import '../../../services/kot_print_service.dart';
import '../../../utils/served_ticks.dart';
import '../../../utils/pay_later_bill.dart';
import '../../../services/auto_kot_print_service.dart';
import '../../../utils/responsive.dart';
import '../../../utils/order_edit_auth.dart';
import '../../../services/live_socket.dart';
import '../../components/voice_order_button.dart';

class OrdersPage extends ConsumerStatefulWidget {
  const OrdersPage({super.key});

  @override
  ConsumerState<OrdersPage> createState() => _OrdersPageState();
}

class _OrdersPageState extends ConsumerState<OrdersPage> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  // OWNER REQUEST 2026-12-05 (website orders page): only owner / superadmin /
  // "Full financial access" managers can delete orders or change quantities.
  bool get _canDeleteOrders => canDeleteOrders(ref.read(authProvider).user);
  bool get _canEditQty => canEditOrderQty(ref.read(authProvider).user);
  // "View Only Orders" (owner turns it on in Staff Manager): no create / add /
  // edit / remove items. Accept, status and payment still work.
  bool get _viewOnly => isViewOnlyOrders(ref.read(authProvider).user);

  // Website: ✏️ on served & paid orders — owner / Full manager, PAID, not SPLIT.
  bool _canEditServed(Map order) =>
      _canEditQty &&
      '${order['paymentStatus']}' == 'PAID' &&
      '${order['paymentMethod']}' != 'SPLIT';

  Widget _editServedButton(Map order, double fontSize) => Tooltip(
        message: 'Edit order (quantity / payment mode)',
        child: InkWell(
          onTap: () => _openEditServed(order),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: const Color(0xFFFDE68A)),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text('✏️', style: TextStyle(fontSize: fontSize, height: 1)),
          ),
        ),
      );

  Future<void> _openEditServed(Map order) async {
    final updated = await showEditServedOrderModal(context, order);
    if (!mounted || updated == null || updated['_id'] == null) return;
    final id = updated['_id'].toString();
    List<dynamic> merge(List<dynamic> list) => [
          for (final o in list)
            (o is Map && o['_id']?.toString() == id) ? {...o, ...updated} : o,
        ];
    setState(() {
      _servedOrders = merge(_servedOrders);
      _orders = merge(_orders);
    });
  }
  List<dynamic> _orders = [];
  List<dynamic> _servedOrders = [];
  List<dynamic> _payLaterOrders = [];
  String _activeFilter = 'All';
  String _searchQuery = '';
  bool _isLoading = false;

  // SERVED period filter
  String _servedDateFilter = 'all';
  String _customStart = '';
  String _customEnd = '';

  // Track newly added items for "New" badge
  final Map<String, List<String>> _newlyAddedItems = {};

  // Track served/ticked items per order (orderId -> { lineId: qty ticked })
  // Same shape as website: an item counts as ticked only while ticked qty >= current quantity
  Map<String, Map<String, num>> _servedItems = {};

  // Discounts typed on pickup / food-truck orders (orderId -> discount), kept
  // on this device until the order is paid or moved to Pay Later.
  Map<String, LocalDiscount> _pickupDiscounts = {};
  String? _discountTargetId;
  // Method picked on a pickup card before Checkout (orderId -> CASH/UPI/CARD)
  Map<String, String> _pickupMethods = {};

  // Same localStorage key as website, persisted via SharedPreferences
  String? _paymentStorageKey;
  bool _paymentStateLoaded = false;

  num _qtyOf(dynamic item) => qtyOf(item);

  // Website getItemRounds() / tick rule, shared with Table Management.
  List<ItemRound> _getItemRounds(dynamic item) => getItemRounds(item);

  bool _isRoundServed(String orderId, ItemRound r) =>
      isRoundServed(_servedItems, orderId, r);

  void _toggleRoundServed(String orderId, ItemRound r) {
    setState(() {
      final orderMap = Map<String, num>.from(_servedItems[orderId] ?? {});
      if ((orderMap[r.key] ?? 0) >= r.qty) {
        orderMap.remove(r.key);
      } else {
        orderMap[r.key] = r.qty;
      }

      final next = Map<String, Map<String, num>>.from(_servedItems);
      if (orderMap.isNotEmpty) {
        next[orderId] = orderMap;
      } else {
        next.remove(orderId);
      }
      _servedItems = next;
    });
    _savePaymentState();
  }

  // Website getServedStats(): counts rows (rounds), not just items.
  ({int done, int all}) _getServedStats(dynamic order) {
    final orderId = (order is Map ? order['_id'] : null)?.toString() ?? '';
    final items = (order is Map) ? order['items'] : null;
    if (items is! List) return (done: 0, all: 0);
    int done = 0, all = 0;
    for (final item in items) {
      if (item is! Map) continue;
      for (final r in _getItemRounds(item)) {
        all++;
        if (_isRoundServed(orderId, r)) done++;
      }
    }
    return (done: done, all: all);
  }

  // 1) Page load par saved state wapas lao
  Future<void> _loadPaymentState(String restaurantId) async {
    _paymentStorageKey = 'liveOrdersPaymentState:$restaurantId';
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_paymentStorageKey!);
      final saved = raw != null ? jsonDecode(raw) : {};
      final servedRaw = saved is Map ? saved['servedItems'] : null;
      if (servedRaw is Map) {
        final parsed = <String, Map<String, num>>{};
        servedRaw.forEach((orderId, lines) {
          if (lines is! Map) return;
          final orderMap = <String, num>{};
          lines.forEach((lineId, qty) {
            final q = num.tryParse(qty.toString());
            if (q != null) orderMap[lineId.toString()] = q;
          });
          if (orderMap.isNotEmpty) parsed[orderId.toString()] = orderMap;
        });
        if (mounted) setState(() => _servedItems = parsed);
      }
      final discountsRaw = saved is Map ? saved['pickupDiscounts'] : null;
      if (discountsRaw is Map) {
        final parsed = <String, LocalDiscount>{};
        discountsRaw.forEach((orderId, d) {
          final discount = LocalDiscount.fromJson(d);
          if (!discount.isEmpty) parsed[orderId.toString()] = discount;
        });
        if (mounted) setState(() => _pickupDiscounts = parsed);
      }
      final methodsRaw = saved is Map ? saved['pickupMethods'] : null;
      if (methodsRaw is Map) {
        final parsed = <String, String>{};
        methodsRaw.forEach((orderId, method) {
          if (method != null) parsed[orderId.toString()] = method.toString();
        });
        if (mounted) setState(() => _pickupMethods = parsed);
      }
    } catch (e) {
      debugPrint("Failed to load payment state: $e");
    }
    _paymentStateLoaded = true;
  }

  // 2) Jab bhi change ho, save karo
  Future<void> _savePaymentState() async {
    if (_paymentStorageKey == null || !_paymentStateLoaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Merge so other fields stored under this key (pickupDiscounts etc.) are kept
      final raw = prefs.getString(_paymentStorageKey!);
      final decoded = raw != null ? jsonDecode(raw) : null;
      final saved = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
      saved['servedItems'] = _servedItems;
      saved['pickupDiscounts'] = _pickupDiscounts.map((id, d) => MapEntry(id, d.toJson()));
      saved['pickupMethods'] = _pickupMethods;
      await prefs.setString(_paymentStorageKey!, jsonEncode(saved));
    } catch (e) {
      debugPrint("Failed to save payment state: $e");
    }
  }

  // Session field from either session shape (user.data.x or user.x).
  dynamic _userField(String key) {
    final user = ref.read(authProvider).user;
    final data = user?['data'];
    return (data is Map ? data[key] : null) ?? user?[key];
  }

  bool get _isFoodTruck => _userField('businessType') == 'FOOD_TRUCK';

  // Website: Discount is offered on pickup orders and on food-truck orders;
  // table orders go to Pay Later without one.
  bool _canDiscount(dynamic order) => _isFoodTruck || isPickupOrder(order);

  LocalDiscount _discountFor(dynamic order) {
    if (order is! Map || !_canDiscount(order)) return LocalDiscount.none;
    return _pickupDiscounts[order['_id']?.toString()] ?? LocalDiscount.none;
  }

  // Website getPickupBill(): GST-inclusive bill with this device's discount
  // (or [discount], for the discount modal's preview).
  PickupBill _pickupBill(dynamic order, [LocalDiscount? discount]) => calculatePickupBill(
        order,
        gstEnabled: _userField('gstEnabled') == true,
        gstRate: numOf(_userField('gstRate')),
        discount: discount ?? _discountFor(order),
      );

  void _setPickupDiscount(String orderId, LocalDiscount discount) {
    setState(() {
      if (discount.isEmpty) {
        _pickupDiscounts.remove(orderId);
      } else {
        _pickupDiscounts[orderId] = discount;
      }
    });
    _savePaymentState();
  }

  // The discount is saved on the order once it is paid or moved to Pay Later.
  void _dropPickupDiscount(dynamic orderId) {
    if (_pickupDiscounts.remove(orderId?.toString()) != null) _savePaymentState();
  }

  // Pay Later partial amounts and state
  final Map<String, TextEditingController> _partialAmounts = {};
  String? _partialCollectingCustomer;

  TextEditingController _getPartialController(String customerName) {
    if (!_partialAmounts.containsKey(customerName)) {
      _partialAmounts[customerName] = TextEditingController();
    }
    return _partialAmounts[customerName]!;
  }

  // Modals & States
  dynamic _viewDetails;
  dynamic _shiftingOrder;
  dynamic _paymentOrder;
  String _newTableValue = '';
  String? _statusUpdating;
  bool _paymentModal = false;
  dynamic _payLaterTarget;
  dynamic _splitTarget;
  bool _splitLoading = false;
  String? _payLaterUpdating;
  String? _paymentUpdating;
  Map<String, dynamic>? _appendTarget;
  final Set<String> _pendingCheckoutIds = {};
  final Set<String> _processedEvents = {};
  final Set<String> _shownPromptKeys = {};

  IO.Socket? _socket;
  SocketKeepAlive? _keepAlive;
  StreamSubscription<LiveEvent>? _refetchSub;

  @override
  void initState() {
    super.initState();
    // Use addPostFrameCallback to avoid illegal state update during build
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (ref.read(authProvider).user != null) {
        _initRoleAndData();
      }
    });
  }

  @override
  void dispose() {
    _refetchSub?.cancel();
    _keepAlive?.dispose();
    _socket?.disconnect();
    _socket?.dispose();
    for (var ctrl in _partialAmounts.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  // initState and build can both schedule init; guard so it runs only once
  bool _initStarted = false;

  Future<void> _initRoleAndData() async {
    final rawUser = ref.read(authProvider).user;
    if (rawUser == null || _socket != null || _initStarted) return; // Already init or no user

    // Robust recovery of restaurantId from different session types
    final String? restaurantId =
        rawUser['restaurantId'] ??
        rawUser['data']?['restaurantId'] ??
        rawUser['restaurant']?['_id'] ??
        rawUser['restaurant'];

    if (restaurantId == null) {
      debugPrint("⚠️ Socket.IO: No restaurantId found in user session.");
      return;
    }

    _initStarted = true;
    if (mounted) {
      setState(() {
        _activeFilter = 'All';
      });
    }

    await _loadPaymentState(restaurantId);
    _setupSocket(restaurantId);
    await _fetchOrders();
    await _fetchPayLaterOrders();
  }

  void _setupSocket(String restaurantId) {
    // forceNew: every Live Orders page gets its OWN connection. Without it
    // socket_io_client hands a new page the cached socket of the page being
    // closed (e.g. Dashboard pill → drawer "Live Orders"), whose dispose()
    // then disconnects it and clears its listeners: the screen stops getting
    // new / cancelled / status events until a manual refresh.
    _socket = IO.io(
      ApiConfig.baseUrl,
      liveSocketOptions(restaurantId, forceNew: true),
    );

    // LIVE ORDERS FIX (website socketfix 2026-12-08): stay in the restaurant
    // room, and reload orders after a reconnect / re-join / app resume.
    _keepAlive = SocketKeepAlive(_socket!, label: 'orders');
    _refetchSub ??= LiveEvents.on({LiveEvents.ordersRefetch}).listen((_) {
      if (mounted) _fetchOrders();
    });

    _socket?.onConnect((_) {
      debugPrint('✅ Socket connected: ${_socket?.id}');
    });

    _socket?.onDisconnect((reason) {
      debugPrint('❌ Socket disconnected: $reason');
    });

    _socket?.onConnectError((err) {
      debugPrint('⚠️ Socket connection error: $err');
    });

    void upsertOrder(dynamic data) {
      if (!mounted) return;
      final newOrder = (data is List && data.isNotEmpty) ? data[0] : data;
      if (newOrder is! Map) return;

      final orderId = newOrder['_id']?.toString() ?? '';
      // Partial Pay Later collection carries only {customerName, type}: refresh
      // that list, never insert it as a (blank) live order.
      if (orderId.isEmpty) {
        if (newOrder['type'] == 'PARTIAL_PAYMENT') _fetchPayLaterOrders();
        return;
      }
      final eventKey = "$orderId-${newOrder['type'] ?? 'base'}-${newOrder['updatedAt'] ?? newOrder['createdAt']}";

      // Socket event deduplication with 10s auto-cleanup
      if (_processedEvents.contains(eventKey)) return;
      _processedEvents.add(eventKey);
      Future.delayed(const Duration(seconds: 10), () => _processedEvents.remove(eventKey));

      final user = ref.read(authProvider).user;
      final userData = (user != null && user['data'] is Map) ? user['data'] : (user ?? {});
      final bool liveOrderKOT = userData['liveOrderKOT'] == true;
      final bool autoPrintKOT = userData['autoPrintKOT'] == true;

      setState(() {
        final idx = _orders.indexWhere((o) => o is Map && o['_id'].toString() == orderId);
        if (idx != -1) {
          if (newOrder['type'] == 'ITEM_ADDED') {
            final newItems = newOrder['newItems'];
            if (newItems is List && newItems.isNotEmpty) {
              final newIds = newItems
                  .map((i) => (i is Map ? (i['item'] is Map ? i['item']['_id'] : i['item']) : i).toString())
                  .toList();
              _newlyAddedItems[orderId] = [
                ...(_newlyAddedItems[orderId] ?? []),
                ...newIds,
              ];

              // TRIGGER 2: Add-on items added to existing order
              // if user.autoPrintKOT == true AND user.liveOrderKOT == false:
              //     showKOTPrompt(order: existingOrder, items: socketData.newItems, isAddOn: true)
              // Note: silent auto-print (liveOrderKOT / skipAutoPrint == false)
              // is handled globally by AutoKotPrintManager in DashboardLayout.
              if (autoPrintKOT && !liveOrderKOT && newOrder['skipAutoPrint'] != false) {
                _showKOTToast(_orders[idx], newItems, true);
              }
            }
            _orders[idx] = {
              ..._orders[idx] as Map,
              'items': newOrder['items'] ?? _orders[idx]['items'],
              'estimatedTotal':
                  newOrder['estimatedTotal'] ?? _orders[idx]['estimatedTotal'],
              'subTotal': newOrder['subTotal'] ?? _orders[idx]['subTotal'],
              'updatedAt': newOrder['updatedAt'],
              if (newOrder['lastAddedItems'] != null)
                'lastAddedItems': newOrder['lastAddedItems'],
            };
          } else {
            _orders[idx] = {..._orders[idx] as Map, ...newOrder};
          }
        } else {
          // TRIGGER 1: New order arrives via socket (not already in local list)
          final status = newOrder['status'];
          if ((status == 'SERVED' || status == 'CANCELLED') && !_pendingCheckoutIds.contains(orderId)) {
            return;
          }

          final items = (newOrder['items'] is List) ? List<dynamic>.from(newOrder['items']) : <dynamic>[];
          // Silent auto-print is done globally by AutoKotPrintManager
          // (DashboardLayout) — printing here too would double-print.
          // Only the semi-auto "PRINT KOT" prompt lives on this page.
          if (autoPrintKOT && !liveOrderKOT && newOrder['skipAutoPrint'] != false) {
            final alreadyPrinted = ref.read(locallyPrintedOrderIds).contains(orderId);
            if (!alreadyPrinted) {
              _showKOTToast(newOrder, items, false);
            }
          }

          _orders.insert(0, newOrder);
        }
      });

      // Pay Later made or settled on another device
      final paymentStatus = newOrder['paymentStatus'];
      if (paymentStatus == 'PAY_LATER' ||
          (paymentStatus == 'PAID' &&
              _payLaterOrders.any((o) => o is Map && o['_id']?.toString() == orderId))) {
        _fetchPayLaterOrders();
      }
    }

    _socket?.on('new_order', upsertOrder);
    _socket?.on('order_status_changed', upsertOrder);
    _socket?.on('order_modified', upsertOrder);
    _socket?.on('order_updated', upsertOrder);

    _socket?.on('order_cancelled', (data) {
      if (!mounted) return;
      final orderId = data is Map ? data['orderId'] : null;
      if (orderId != null) {
        setState(() {
          _orders.removeWhere(
            (o) => o is Map && o['_id'].toString() == orderId.toString(),
          );
        });
      }
    });
  }

  void _showKOTToast(dynamic order, List<dynamic> itemsToShow, bool isAddOn) {
    if (!mounted) return;
    // Step 1: Filter out skipKitchen items
    final kitchenItems = itemsToShow
        .where((i) => i is Map && i['skipKitchen'] != true)
        .toList();
    if (kitchenItems.isEmpty) return; // Nothing to print

    final orderId = order['_id']?.toString() ?? '';
    final promptKey = "kot-$orderId-${isAddOn ? 'addon' : 'new'}-${kitchenItems.length}";
    if (_shownPromptKeys.contains(promptKey)) return;
    _shownPromptKeys.add(promptKey);
    Future.delayed(const Duration(seconds: 15), () => _shownPromptKeys.remove(promptKey));

    final title = isAddOn ? "Add-on Order" : "New Order";
    // Pickup orders have no table number: show the customer name instead.
    final table = isPickupOrder(order)
        ? orTextFallback(order['customerName'], "NA")
        : "Table ${order['tableNumber']}";

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Text('🧾 ', style: TextStyle(fontSize: 20)),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$title — $table',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  Text(
                    '${kitchenItems.length} items to print',
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
        action: SnackBarAction(
          label: 'PRINT KOT',
          textColor: Colors.orange,
          onPressed: () {
            // TRIGGER 4: User taps "PRINT KOT" button
            _printKOT(order, itemsToShow, isAddOn);
          },
        ),
        duration: const Duration(seconds: 15),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _silentPrintKOT(dynamic order, List<dynamic> items, bool isAddOn) async {
    try {
      final orderId = (order is Map ? order['_id'] : order)?.toString() ?? '';
      final tableNumber = (order is Map ? order['tableNumber'] ?? order['tableName'] : null)?.toString();
      final customerName = (order is Map ? order['customerName'] : null)?.toString();
      final user = ref.read(authProvider).user;
      final restName = user?['restaurants']?[0]?['name'] ?? user?['data']?['restaurants']?[0]?['name'] ?? user?['name'];

      final kotService = ref.read(kotPrintServiceProvider);
      await kotService.printKOT(
        orderId: orderId,
        items: items,
        isAddOn: isAddOn,
        tableNumber: tableNumber,
        customerName: customerName,
        restaurantName: restName?.toString(),
      );
    } catch (e) {
      debugPrint("❌ Silent KOT print failed: $e");
    }
  }

  Future<void> _printKOT(dynamic order, List<dynamic> itemsToShow, bool isAddOn) async {
    try {
      final orderId = (order is Map ? order['_id'] : order)?.toString() ?? '';
      final tableNumber = (order is Map ? order['tableNumber'] ?? order['tableName'] : null)?.toString();
      final customerName = (order is Map ? order['customerName'] : null)?.toString();
      final user = ref.read(authProvider).user;
      final restName = user?['restaurants']?[0]?['name'] ?? user?['data']?['restaurants']?[0]?['name'] ?? user?['name'];

      final kotService = ref.read(kotPrintServiceProvider);
      await kotService.printKOT(
        orderId: orderId,
        items: itemsToShow,
        isAddOn: isAddOn,
        tableNumber: tableNumber,
        customerName: customerName,
        restaurantName: restName?.toString(),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('KOT sent to printer ✓'),
            backgroundColor: Colors.green,
            duration: Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('KOT Print Failed: $e'),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
  }

  // Website: MenuModal is a full-screen overlay (fixed inset-0), not a drawer.
  void _openMenuModal() {
    if (blockIfViewOnly(context, ref.read(authProvider).user)) return;
    showMenuModalFullScreen(
      context,
      sendAppendOrder: _appendTarget,
      onOrderPlaced: (newOrder) {
        if (!mounted) return;
        _fetchOrders();
        if (newOrder is Map) {
          setState(() {
            final orderId = newOrder['_id'];
            final idx = _orders.indexWhere((o) => o is Map && o['_id'].toString() == orderId.toString());
            if (idx != -1) {
              _orders[idx] = newOrder;
            } else {
              _orders.insert(0, newOrder);
            }
          });
        }
      },
      onClosed: () {
        if (mounted) setState(() => _appendTarget = null);
      },
    );
  }

  Future<void> _fetchOrders() async {
    setState(() => _isLoading = true);
    try {
      final data = await apiFetch('/api/admin/orders/live');
      if (mounted && data is List) {
        bool pickupStatePruned = false;
        setState(() {
          final pendingOrders = _orders
              .where((o) =>
                  o is Map &&
                  _pendingCheckoutIds.contains(o['_id'].toString()))
              .toList();

          final newOrders = List<dynamic>.from(data);
          for (var po in pendingOrders) {
            final exists = newOrders.any((o) =>
                o is Map && o['_id'].toString() == po['_id'].toString());
            if (!exists) {
              newOrders.add(po);
            }
          }
          _orders = newOrders;

          // A discount or picked method lasts only while its order is live
          final liveIds = newOrders.map((o) => o is Map ? o['_id']?.toString() : null).toSet();
          final before = _pickupDiscounts.length + _pickupMethods.length;
          _pickupDiscounts.removeWhere((id, _) => !liveIds.contains(id));
          _pickupMethods.removeWhere((id, _) => !liveIds.contains(id));
          pickupStatePruned = _pickupDiscounts.length + _pickupMethods.length != before;
        });
        if (pickupStatePruned) _savePaymentState();
      }
    } catch (e) {
      debugPrint("Live Orders Error: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _fetchServedOrders([String dateFilter = 'all', String? start, String? end]) async {
    setState(() => _isLoading = true);
    try {
      String url = '/api/orders/served';
      final List<String> params = [];
      if (dateFilter != 'all') params.add('dateFilter=$dateFilter');
      if (dateFilter == 'custom' && start != null && end != null && start.isNotEmpty && end.isNotEmpty) {
        params.add('startDate=$start');
        params.add('endDate=$end');
      }
      if (params.isNotEmpty) {
        url += '?${params.join('&')}';
      }
      final data = await apiFetch(url);
      if (mounted && data is Map && data['orders'] != null) {
        setState(
          () => _servedOrders = data['orders'] is List ? data['orders'] : [],
        );
      }
    } catch (e) {
      debugPrint("Served Orders Error: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _fetchPayLaterOrders() async {
    try {
      final data = await apiFetch('/api/admin/orders/pay-later');
      if (mounted && data is Map && data['orders'] != null) {
        setState(
          () => _payLaterOrders = data['orders'] is List ? data['orders'] : [],
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to fetch pay later orders: $e')),
        );
      }
    }
  }

  Future<void> _clearPayLaterPayment(dynamic order, String method) async {
    try {
      setState(() => _paymentUpdating = '${order['_id']}-$method');
      await apiFetch(
        '/api/admin/orders/${order['_id']}/clear-pay-later',
        method: 'PATCH',
        data: {'paymentMethod': method},
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Payment collected via $method',
              style: const TextStyle(color: Colors.white),
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
      setState(() {
        _orders.removeWhere((o) => o is Map && o['_id'] == order['_id']);
        _payLaterOrders.removeWhere(
          (o) => o is Map && o['_id'] == order['_id'],
        );
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Payment failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _paymentUpdating = null);
    }
  }

  Future<void> _handleSplitPayment(
    dynamic order,
    List<Map<String, dynamic>> payments,
  ) async {
    try {
      setState(() => _splitLoading = true);
      await apiFetch(
        '/api/orders/split-payment',
        method: 'POST',
        data: {'orderId': order['_id'], 'payments': payments},
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Split payment collected',
              style: TextStyle(color: Colors.white),
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
      setState(() {
        _pendingCheckoutIds.add(order['_id'].toString());
        _splitTarget = null;
      });
      await _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _splitLoading = false);
    }
  }

  // Shows the bill error (e.g. a flat discount now above a smaller bill)
  // and returns true when the order can't be paid as it stands.
  bool _blockedByBillError(PickupBill bill) {
    if (bill.error == null) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Discount: ${bill.error}'), backgroundColor: Colors.red),
    );
    return true;
  }

  // Website checkout (pickup, and food truck with a discount): collect-payment
  // saves this device's discount and closes the order (PAID + SERVED).
  Future<void> _collectWithDiscount(dynamic order, String method, {required bool printBill}) async {
    final orderId = order['_id'].toString();
    final discount = _discountFor(order);
    if (_blockedByBillError(_pickupBill(order))) return;
    try {
      setState(() => _paymentUpdating = '$orderId-$method');
      await apiFetch(
        '/api/admin/orders/collect-payment',
        method: 'PATCH',
        data: {
          'orderId': order['_id'],
          'paymentMethod': method,
          'discountType': discount.type,
          'discountValue': discount.numeric,
        },
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Paid via $method${discount.isEmpty ? '' : ' (discount applied)'} ✓'),
            backgroundColor: Colors.green,
          ),
        );
        setState(() {
          _orders.removeWhere((o) => o is Map && o['_id'].toString() == orderId);
          _pickupDiscounts.remove(orderId);
          _pickupMethods.remove(orderId);
        });
        _savePaymentState();
      }
      if (printBill) {
        _printOrderBill(order);
      }
      await _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Payment failed: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _paymentUpdating = null);
    }
  }

  void _setPickupMethod(String orderId, String? method) {
    setState(() {
      if (method == null) {
        _pickupMethods.remove(orderId);
      } else {
        _pickupMethods[orderId] = method;
      }
    });
    _savePaymentState();
  }

  Future<void> _handleCollectEarly(dynamic order, String method) async {
    // collect-early can't carry a discount
    if (!_discountFor(order).isEmpty) {
      return _collectWithDiscount(order, method, printBill: _userField('autoPrintBill') == true);
    }
    try {
      setState(() => _paymentUpdating = '${order['_id']}-$method');
      await apiFetch(
        '/api/orders/collect-early',
        method: 'POST',
        data: {'orderId': order['_id'], 'paymentMethod': method},
      );
      if (mounted) {
        setState(() {
          _pendingCheckoutIds.add(order['_id'].toString());
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Payment collected via $method ✓'),
            backgroundColor: Colors.green,
          ),
        );
      }
      await _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _paymentUpdating = null);
    }
  }

  Future<void> _handleCollectAndServe(dynamic order, String method) async {
    try {
      setState(() => _paymentUpdating = '${order['_id']}-$method');
      await apiFetch(
        '/api/admin/orders/${order['_id']}/status',
        method: 'PATCH',
        data: {'status': 'SERVED'},
      );
      await apiFetch(
        '/api/admin/orders/collect-payment',
        method: 'PATCH',
        data: {'orderId': order['_id'], 'paymentMethod': method},
      );
      final autoPrintBill = ref.read(authProvider).user?['autoPrintBill'] == true ||
          ref.read(authProvider).user?['data']?['autoPrintBill'] == true;
      if (autoPrintBill) {
        _printOrderBill(order);
      }
      setState(() {
        _orders.removeWhere((o) => o['_id'].toString() == order['_id'].toString());
      });
      await _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _paymentUpdating = null);
    }
  }

  Future<void> _handlePayLater(
    dynamic order,
    String customerName,
    num paidNow,
    num? remaining,
  ) async {
    final discount = _discountFor(order);
    final bill = _pickupBill(order);
    if (_blockedByBillError(bill)) return;
    try {
      setState(() => _payLaterUpdating = order['_id']);
      final res = await apiFetch(
        '/api/admin/orders/${order['_id']}/pay-later',
        method: 'PATCH',
        data: {
          'customerName': customerName,
          'paidNow': paidNow,
          'remaining': remaining,
          // Backend applies the discount to billTotal (GST-inclusive, before
          // discount) and saves discount, finalAmount and partialPayment.
          'discountType': discount.type,
          'discountValue': discount.numeric,
          'billTotal': bill.total,
        },
      );
      _dropPickupDiscount(order['_id']);
      final updatedOrder = (res is Map && res['order'] != null)
          ? res['order']
          : res;
      setState(() {
        final idx = _orders.indexWhere(
          (o) => o is Map && o['_id'] == order['_id'],
        );
        if (idx != -1) {
          _orders[idx] = {
            ..._orders[idx] as Map,
            'customerName': updatedOrder['customerName'] ?? customerName,
            'paymentStatus': 'PAY_LATER',
            'status': 'SERVED',
          };
        }
      });
      await _fetchPayLaterOrders();
      final authState = ref.read(authProvider);
      final isRestaurant = authState.user?['businessType'] == "RESTAURANT" || authState.user?['data']?['businessType'] == "RESTAURANT";
      if (mounted && !isRestaurant) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              paidNow > 0
                  ? '₹${inr(paidNow)} collected, ₹${inr(remaining ?? 0)} pending for $customerName'
                  : 'Pay Later saved for $customerName',
            ),
            backgroundColor: Colors.green,
          ),
        );
      }
      setState(() => _payLaterTarget = null);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to mark pay later: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _payLaterUpdating = null);
    }
  }

  void _initiatePayLater(dynamic order) {
    setState(() {
      _payLaterTarget = {
        'order': order,
        // Placeholders like "Guest" are not prefilled.
        'defaultName': realCustomerName(order) ?? '',
      };
    });
  }

  Future<dynamic> _removeItemFromOrder(String orderId, String itemId) async {
    return await apiFetch(
      '/api/admin/orders/$orderId/remove-item',
      method: 'PATCH',
      data: {'itemId': itemId},
    );
  }

  void _onFilterChanged(String filter) {
    setState(() => _activeFilter = filter);
    if (filter == 'SERVED') {
      _fetchServedOrders(
        _servedDateFilter,
        _customStart.isNotEmpty ? _customStart : null,
        _customEnd.isNotEmpty ? _customEnd : null,
      );
    } else if (filter == 'PAY_LATER') {
      _fetchPayLaterOrders();
    }
  }

  Future<void> _cancelOrder(String orderId) async {
    final isArchived = _payLaterOrders.any((o) => o is Map && o['_id']?.toString() == orderId) ||
        _servedOrders.any((o) => o is Map && o['_id']?.toString() == orderId);

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          isArchived ? 'Delete this order?' : 'Cancel Order?',
          style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18.sp),
        ),
        content: Text(
          isArchived
              ? "This order will be removed from sales records permanently."
              : "This action cannot be undone.",
          style: TextStyle(fontSize: 14.sp),
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24.r),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              isArchived ? 'Keep Order' : 'No, keep it',
              style: TextStyle(
                color: Colors.grey,
                fontWeight: FontWeight.bold,
                fontSize: 12.sp,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16.r),
              ),
              padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
            ),
            child: Text(
              isArchived ? 'Yes, Delete' : 'Yes, cancel it!',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.sp),
            ),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await apiFetch('/api/admin/orders/$orderId/cancel', method: 'PATCH');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(isArchived ? 'Order deleted!' : 'Order Cancelled!'),
            backgroundColor: Colors.green,
          ),
        );
        setState(() {
          _orders.removeWhere((o) => o is Map && o['_id']?.toString() == orderId);
          _servedOrders.removeWhere((o) => o is Map && o['_id']?.toString() == orderId);
          _payLaterOrders.removeWhere((o) => o is Map && o['_id']?.toString() == orderId);
        });
      }
      _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _confirmTableShift() async {
    if (_newTableValue.isEmpty ||
        (_shiftingOrder != null &&
            _newTableValue == _shiftingOrder['tableNumber']?.toString())) {
      setState(() => _shiftingOrder = null);
      return;
    }
    try {
      await apiFetch(
        '/api/admin/orders/${_shiftingOrder['_id']}/shift',
        method: 'PATCH',
        data: {'newTableNumber': _newTableValue},
      );
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Table Shifted!')));
      }
      setState(() {
        _shiftingOrder = null;
        _newTableValue = "";
      });
      _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _collectPayment(String method) async {
    if (_paymentOrder == null) return;
    try {
      await apiFetch(
        '/api/orders/collect-early',
        method: 'POST',
        data: {'orderId': _paymentOrder['_id'], 'paymentMethod': method},
      );
      setState(() {
        _pendingCheckoutIds.add(_paymentOrder['_id'].toString());
        _paymentModal = false;
        _paymentOrder = null;
      });
      _fetchOrders();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Payment Collected!')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Payment Failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _updateStatus(dynamic order, String nextStatus) async {
    try {
      setState(() => _statusUpdating = order['_id']);
      final result = await apiFetch(
        '/api/admin/orders/${order['_id']}/status',
        method: 'PATCH',
        data: {'status': nextStatus},
      );
      if (mounted) {
        setState(() {
          _newlyAddedItems.remove(order['_id']?.toString());
        });
      }
      if (nextStatus == 'ACCEPTED') {
        // TRIGGER 3: Admin Accepts Order (Status -> ACCEPTED)
        final updatedOrder = (result is Map && result['order'] != null)
            ? result['order']
            : (result is Map ? result : order);
        final user = ref.read(authProvider).user;
        final userData = (user != null && user['data'] is Map) ? user['data'] : (user ?? {});
        final bool liveOrderKOT = userData['liveOrderKOT'] == true;
        final bool autoPrintKOT = userData['autoPrintKOT'] == true;

        final items = (updatedOrder['items'] is List)
            ? List<dynamic>.from(updatedOrder['items'])
            : ((order is Map && order['items'] is List)
                ? List<dynamic>.from(order['items'])
                : <dynamic>[]);

        if (liveOrderKOT) {
          // Skip if the global auto-KOT already printed it on arrival
          final acceptedId = (updatedOrder is Map ? updatedOrder['_id'] : order['_id'])?.toString() ?? '';
          if (!ref.read(autoKotPrintManagerProvider).wasAutoPrinted(acceptedId)) {
            _silentPrintKOT(updatedOrder, items, false);
          }
        } else if (autoPrintKOT) {
          _showKOTToast(updatedOrder, items, false);
        }
      } else if (nextStatus == 'SERVED') {
        _printOrderBill(order);
        setState(() {
          _pendingCheckoutIds.remove(order['_id'].toString());
        });
      }
      await _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _statusUpdating = null);
    }
  }

  Future<void> _printOrderBill(dynamic order) async {
    final orderId = (order is Map ? order['_id'] : order)?.toString();
    if (orderId == null || orderId.isEmpty) return;

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Fetching bill...'),
          duration: Duration(seconds: 1),
          backgroundColor: Colors.blueGrey,
        ),
      );
    }

    try {
      // Step 1: Fetch bill data from backend (try print-bill or bill-preview)
      Map<String, dynamic>? bill;
      try {
        final data = await apiFetch('/api/admin/orders/$orderId/print-bill', method: 'PATCH');
        if (data != null && data['bill'] != null) {
          bill = Map<String, dynamic>.from(data['bill'] as Map);
        }
      } catch (e) {
        debugPrint("print-bill PATCH failed: $e, trying bill-preview...");
      }

      if (bill == null) {
        try {
          final data = await apiFetch('/api/admin/orders/$orderId/bill-preview', method: 'GET');
          if (data != null && data['bill'] != null) {
            bill = Map<String, dynamic>.from(data['bill'] as Map);
          }
        } catch (e) {
          debugPrint("bill-preview GET failed: $e");
        }
      }

      if (bill == null && order is Map) {
        // Fallback: build bill directly from order object so printing never fails
        bill = {
          '_id': orderId,
          'orderId': orderId,
          'tableNumber': (order['tableNumber'] ?? order['tableName'])?.toString(),
          'items': order['items'],
          'subTotal': order['subTotal'] ?? order['totalAmount'] ?? order['total'] ?? 0,
          'gstRate': order['gstRate'] ?? 0,
          'gstAmount': order['gstAmount'] ?? 0,
          'total': order['total'] ?? order['totalAmount'] ?? order['finalAmount'] ?? 0,
        };
      }

      if (bill == null) {
        throw Exception('Invalid bill response from server');
      }

      // Populate restaurantName & tableNumber if missing
      final user = ref.read(authProvider).user;
      final restName = user?['restaurants']?[0]?['name'] ?? user?['data']?['restaurants']?[0]?['name'] ?? user?['name'];
      if (restName != null && bill['restaurantName'] == null) {
        bill['restaurantName'] = restName.toString();
      }
      final tableNum = (order is Map ? (order['tableNumber'] ?? order['tableName']) : null)?.toString();
      if (tableNum != null && bill['tableNumber'] == null) {
        bill['tableNumber'] = tableNum;
      }
      if (bill['orderId'] == null) {
        bill['orderId'] = orderId;
      }

      // Step 2: Route through KotPrintService (Bluetooth → backend fallback)
      final kotService = ref.read(kotPrintServiceProvider);
      await kotService.printBill(bill: bill);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('✅ Bill sent to printer'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Printer Error: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }


  List<Map<String, dynamic>> _getGroupedPayLaterOrders() {
    // Totals use each order's saved finalAmount (after GST and discount).
    final list = groupPayLaterOrders(_payLaterOrders);

    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      return list.where((g) {
        final name = (g['customerName'] ?? '').toString().toLowerCase();
        if (name.contains(q)) return true;
        final ords = g['orders'] as List<dynamic>;
        return ords.any((o) {
          final id = (o['_id'] ?? '').toString().toLowerCase();
          return id.length >= 4 && id.substring(id.length - 4).contains(q);
        });
      }).toList();
    }

    return list;
  }

  Future<void> _handleCollectPartialPayLater(Map<String, dynamic> group, String method) async {
    final customerName = group['customerName']?.toString() ?? '';
    final ctrl = _getPartialController(customerName);
    final amount = num.tryParse(ctrl.text.trim()) ?? 0;
    final double totalOwed = (group['totalOwed'] as num?)?.toDouble() ?? 0.0;

    if (amount <= 0) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Enter a valid amount'), backgroundColor: Colors.red),
        );
      }
      return;
    }
    if (amount > totalOwed) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Amount cannot exceed ₹${inr(totalOwed)} owed'), backgroundColor: Colors.red),
        );
      }
      return;
    }

    try {
      setState(() => _partialCollectingCustomer = customerName);
      await apiFetch(
        '/api/admin/orders/pay-later/collect-partial',
        method: 'PATCH',
        data: {
          'customerName': customerName,
          'amount': amount,
          'paymentMethod': method,
        },
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('₹${inr(amount)} collected via $method ✓'),
            backgroundColor: Colors.green,
          ),
        );
      }
      ctrl.clear();
      await _fetchPayLaterOrders();
      await _fetchOrders();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to collect partial payment: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _partialCollectingCustomer = null);
    }
  }

  Future<void> _handleSettleAllPayLater(Map<String, dynamic> group, String method) async {
    final orders = List<dynamic>.from(group['orders'] ?? []);
    for (var order in orders) {
      if (order is Map) {
        await _clearPayLaterPayment(order, method);
      }
    }
    await _fetchPayLaterOrders();
    await _fetchOrders();
  }

  List<Map<String, dynamic>> _getTopSelling() {
    final Map<String, Map<String, dynamic>> counts = {};
    for (var order in _servedOrders) {
      if (order is! Map) continue;
      final items = order['items'];
      if (items is! List) continue;
      for (var item in items) {
        if (item is! Map) continue;
        final name = item['name']?.toString() ?? 'Unknown';
        final qty = num.tryParse(item['quantity']?.toString() ?? '0') ?? 0;
        final price = num.tryParse((item['basePrice'] ?? 0).toString()) ?? 0;
        if (counts.containsKey(name)) {
          counts[name]!['totalQty'] += qty;
          counts[name]!['revenue'] += (price * qty);
        } else {
          counts[name] = {
            'name': name,
            'totalQty': qty,
            'revenue': (price * qty),
          };
        }
      }
    }
    final list = counts.values.toList();
    list.sort((a, b) => (b['totalQty'] as num).compareTo(a['totalQty'] as num));
    return list.take(4).toList();
  }

  /// Compact order-card button matching the website
  /// (rounded-lg, border, text-[8px] font-black uppercase).
  Widget _webCardButton({
    required String label,
    required Color bg,
    required Color border,
    required Color fg,
    required VoidCallback? onPressed,
    double vertical = 8,
    double letterSpacing = 0.4,
    IconData? icon,
  }) {
    final text = Text(
      label,
      textAlign: TextAlign.center,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 8,
        fontWeight: FontWeight.w900,
        color: fg,
        letterSpacing: letterSpacing,
      ),
    );
    return Expanded(
      child: Opacity(
        opacity: onPressed == null ? 0.6 : 1,
        child: Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: border),
          ),
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: vertical),
              child: icon == null
                  ? text
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(icon, size: 9, color: fg),
                        const SizedBox(width: 4),
                        Flexible(child: text),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  /// Website pickup card footer: Payable, then the method buttons with
  /// Split / Pay Later / Discount, or — once a method is picked —
  /// "Paid via X" with Checkout (and Print Bill when auto-print is on).
  Widget _buildPickupPayment(dynamic order) {
    final orderId = order['_id'].toString();
    final bill = _pickupBill(order);
    final hasDiscount = bill.discountAmount > 0;
    final method = _pickupMethods[orderId];
    final bool anyPaying = _paymentUpdating != null;
    final bool paying = _paymentUpdating?.startsWith(orderId) ?? false;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildPayableRow(bill),
        const SizedBox(height: 6),
        if (method == null) ...[
          const Text(
            'COLLECT PAYMENT',
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w900,
              color: Color(0xFFFB923C),
              letterSpacing: 0.8,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (final m in const ['CASH', 'UPI', 'CARD']) ...[
                if (m != 'CASH') const SizedBox(width: 4),
                _webCardButton(
                  label: m,
                  bg: const Color(0xFFF1F5F9),
                  border: const Color(0xFFF1F5F9),
                  fg: const Color(0xFF0F172A),
                  vertical: 6,
                  onPressed: anyPaying ? null : () => _setPickupMethod(orderId, m),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _webCardButton(
                label: '✂ SPLIT',
                bg: const Color(0xFFF5F3FF),
                border: const Color(0xFFDDD6FE),
                fg: const Color(0xFF7C3AED),
                vertical: 6,
                onPressed: () => setState(() => _splitTarget = order),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _webCardButton(
                label: _payLaterUpdating == order['_id'] ? '...' : 'PAY LATER',
                bg: const Color(0xFFFFFBEB),
                border: const Color(0xFFFDE68A),
                fg: const Color(0xFFD97706),
                vertical: 6,
                letterSpacing: 0.8,
                onPressed: _payLaterUpdating == order['_id'] ? null : () => _initiatePayLater(order),
              ),
              const SizedBox(width: 4),
              _webCardButton(
                label: hasDiscount ? 'DISCOUNT · −₹${inr(bill.discountAmount)}' : 'DISCOUNT',
                bg: hasDiscount ? const Color(0xFFF97316) : const Color(0xFFFFF7ED),
                border: hasDiscount ? const Color(0xFFF97316) : const Color(0xFFFED7AA),
                fg: hasDiscount ? Colors.white : const Color(0xFFEA580C),
                vertical: 6,
                letterSpacing: 0.8,
                onPressed: () => _openDiscount(order),
              ),
            ],
          ),
        ] else
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFD1FAE5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Tap to pick another method
                InkWell(
                  onTap: anyPaying ? null : () => _setPickupMethod(orderId, null),
                  child: Text(
                    '✓ PAID VIA $method',
                    style: const TextStyle(
                      fontSize: 8,
                      fontWeight: FontWeight.w900,
                      color: Color(0xFF059669),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _webCardButton(
                      label: paying ? '...' : 'CHECKOUT',
                      bg: const Color(0xFF10B981),
                      border: const Color(0xFF10B981),
                      fg: Colors.white,
                      vertical: 6,
                      letterSpacing: 0.8,
                      onPressed: anyPaying || bill.error != null
                          ? null
                          : () => _collectWithDiscount(order, method, printBill: false),
                    ),
                    if (_userField('autoPrintBill') == true) ...[
                      const SizedBox(width: 4),
                      _webCardButton(
                        label: paying ? '...' : 'PRINT BILL',
                        icon: LucideIcons.printer,
                        bg: const Color(0xFFFF5C00),
                        border: const Color(0xFFFF5C00),
                        fg: Colors.white,
                        vertical: 6,
                        letterSpacing: 0.8,
                        onPressed: anyPaying || bill.error != null
                            ? null
                            : () => _collectWithDiscount(order, method, printBill: true),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  void _openDiscount(dynamic order) =>
      setState(() => _discountTargetId = order['_id']?.toString());

  /// Website pickup "Payable" row (px-2 py-1.5 bg-slate-50 rounded-lg):
  /// the bill after GST and this device's discount.
  Widget _buildPayableRow(PickupBill bill, {bool large = false}) {
    final label = bill.discountAmount > 0
        ? 'PAYABLE (−₹${inr(bill.discountAmount)})'
        : bill.gstRate > 0
            ? 'PAYABLE (GST ${inr(bill.gstRate)}%)'
            : 'PAYABLE';
    return Container(
      padding: EdgeInsets.symmetric(horizontal: large ? 10.w : 8, vertical: large ? 8.h : 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(large ? 10.r : 8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: large ? 9.sp : 8,
                fontWeight: FontWeight.w900,
                color: const Color(0xFF94A3B8),
              ),
            ),
          ),
          Text(
            '₹${inr(bill.finalAmount)}',
            style: TextStyle(
              fontSize: large ? 15.sp : 14,
              fontWeight: FontWeight.w900,
              color: const Color(0xFF059669),
            ),
          ),
        ],
      ),
    );
  }

  /// Website Discount button on the food-truck card: orange outline, filled
  /// once a discount is set.
  Widget _buildDiscountButton(dynamic order, PickupBill bill) {
    final active = bill.discountAmount > 0;
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton(
        onPressed: () => _openDiscount(order),
        style: OutlinedButton.styleFrom(
          backgroundColor: active ? const Color(0xFFF97316) : const Color(0xFFFFF7ED),
          foregroundColor: active ? Colors.white : const Color(0xFFEA580C),
          side: BorderSide(color: active ? const Color(0xFFF97316) : const Color(0xFFFED7AA)),
          padding: EdgeInsets.symmetric(vertical: 10.h),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10.r),
          ),
        ),
        child: Text(
          active ? 'DISCOUNT · −₹${inr(bill.discountAmount)}' : 'DISCOUNT',
          style: TextStyle(
            fontSize: 9.sp,
            fontWeight: FontWeight.w900,
          ),
        ),
      ),
    );
  }

  String _formatTime(dynamic dateStr) {
    if (dateStr == null) return '';
    final dt = DateTime.tryParse(dateStr.toString())?.toLocal();
    if (dt == null) return '';
    final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final minute = dt.minute.toString().padLeft(2, '0');
    final amPm = dt.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $amPm';
  }

  String _formatDateTime(dynamic dateStr) {
    if (dateStr == null) return '';
    final dt = DateTime.tryParse(dateStr.toString())?.toLocal();
    if (dt == null) return '';
    const months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEPT', 'OCT', 'NOV', 'DEC'];
    final day = dt.day.toString().padLeft(2, '0');
    final month = months[dt.month - 1];
    final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final minute = dt.minute.toString().padLeft(2, '0');
    final amPm = dt.hour >= 12 ? 'PM' : 'AM';
    return '$day $month • $hour:$minute $amPm';
  }

  Widget _buildStatusBadge(String status) {
    Color bg;
    Color border;
    Color text;
    String label;

    switch (status) {
      case 'NEW':
        bg = const Color(0xFFEFF6FF);
        border = const Color(0xFFBFDBFE);
        text = const Color(0xFF2563EB);
        label = 'NEW';
        break;
      case 'ACCEPTED':
        bg = const Color(0xFFEEF2FF);
        border = const Color(0xFFC7D2FE);
        text = const Color(0xFF4F46E5);
        label = 'ACCEPTED';
        break;
      case 'PREPARING':
        bg = const Color(0xFFFFF7ED);
        border = const Color(0xFFFED7AA);
        text = const Color(0xFFEA580C);
        label = 'COOKING';
        break;
      case 'READY':
        bg = const Color(0xFFFAF5FF);
        border = const Color(0xFFE9D5FF);
        text = const Color(0xFF9333EA);
        label = 'READY';
        break;
      case 'SERVED':
        bg = const Color(0xFFF0FDF4);
        border = const Color(0xFFDCFCE7);
        text = const Color(0xFF16A34A);
        label = 'SERVED';
        break;
      default:
        bg = const Color(0xFFEFF6FF);
        border = const Color(0xFFBFDBFE);
        text = const Color(0xFF2563EB);
        label = status;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.checkCircle2, size: 8, color: text),
          SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w900,
              color: text,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }

  // Merge the server's updated order into the local list (or drop it when the
  // backend cancelled it because its last item was removed).
  void _applyOrderUpdate(String orderId, dynamic res) {
    setState(() {
      final updatedOrder = (res is Map && res['order'] != null) ? res['order'] : res;
      final idx = _orders.indexWhere((o) => o is Map && o['_id'].toString() == orderId);
      if (idx != -1) {
        if (res is Map && res['cancelled'] == true) {
          _orders.removeAt(idx);
        } else if (updatedOrder is Map) {
          _orders[idx] = {
            ..._orders[idx] as Map,
            'items': updatedOrder['items'],
            'estimatedTotal': updatedOrder['estimatedTotal'],
            'subTotal': updatedOrder['subTotal'],
          };
        }
      }
    });
  }

  // Website ✕ button: a single-round item removes the whole line (as before);
  // for a multi-round item the ✕ sits only on the newest round and cuts just
  // that round's quantity.
  Future<void> _removeRound(dynamic order, Map item, ItemRound r) async {
    final orderId = order['_id'].toString();
    try {
      if (!r.isRound) {
        final res = await _removeItemFromOrder(orderId, item['_id'].toString());
        if (!mounted) return;
        _applyOrderUpdate(orderId, res);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Item removed')),
        );
      } else {
        // quantity change: owner / Full manager must type their own password
        final editPassword = await getEditPassword(context);
        if (editPassword == null) return; // cancelled
        dynamic res;
        try {
          res = await apiFetch(
            '/api/orders/$orderId/update-item',
            method: 'PATCH',
            data: {
              'lineId': item['_id'],
              'quantity': _qtyOf(item) - r.qty,
              'skipAutoPrint': true,
              'editPassword': editPassword,
            },
          );
        } catch (editErr) {
          if (isEditPasswordError(editErr)) forgetEditPassword();
          rethrow;
        }
        if (!mounted) return;
        _applyOrderUpdate(orderId, res);
        setState(() {
          final orderMap = Map<String, num>.from(_servedItems[orderId] ?? {});
          orderMap.remove(r.key);
          _servedItems = {..._servedItems, orderId: orderMap};
        });
        _savePaymentState();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${r.qty}x removed')),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $err')),
        );
      }
    }
  }

  Widget _buildOrderItemRow(dynamic order, dynamic item, bool isPayLaterOrder) {
    if (item is! Map) return const SizedBox.shrink();
    final itemData = item['item'];
    final itemName = (itemData is Map ? itemData['branchName'] : null) ?? item['name'] ?? '';
    final unitPrice = num.tryParse(((itemData is Map ? itemData['branchPrice'] : null) ?? item['basePrice'] ?? 0).toString()) ?? 0;

    final canRemove = order['status'] != 'SERVED' &&
        order['status'] != 'CANCELLED' &&
        order['paymentStatus'] != 'PAID' &&
        !isPayLaterOrder &&
        _activeFilter != 'SERVED';

    final canTick = canRemove;
    final rounds = _getItemRounds(item);
    final note = (item['note'] ??
            item['notes'] ??
            item['instruction'] ??
            item['instructions'] ??
            item['specialInstructions'] ??
            (item['item'] is Map
                ? (item['item']['note'] ?? item['item']['notes'] ?? item['item']['instruction'])
                : null) ??
            '')
        .toString()
        .trim();

    // Website: space-y-1 between the rounds of one item, note once under all rounds.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int i = 0; i < rounds.length; i++) ...[
          if (i > 0) const SizedBox(height: 4),
          _buildRoundRow(
            order: order,
            item: item,
            r: rounds[i],
            itemName: itemName.toString(),
            unitPrice: unitPrice,
            canTick: canTick,
            canRemove: canRemove,
          ),
        ],

        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 22),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFFED7AA)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('📝', style: TextStyle(fontSize: 9)),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      note,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFFC2410C),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildRoundRow({
    required dynamic order,
    required Map item,
    required ItemRound r,
    required String itemName,
    required num unitPrice,
    required bool canTick,
    required bool canRemove,
  }) {
    final orderId = order['_id']?.toString() ?? '';
    final isTicked = _isRoundServed(orderId, r);
    final showNew = r.isRound && r.index > 0 && !isTicked;
    final roundTime = r.isRound && r.at != null ? _formatTime(r.at).toLowerCase() : '';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (canTick) ...[
                GestureDetector(
                  onTap: () => _toggleRoundServed(orderId, r),
                  child: Container(
                    margin: const EdgeInsets.only(top: 2),
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: isTicked ? const Color(0xFF10B981) : Colors.white,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isTicked ? const Color(0xFF10B981) : const Color(0xFFCBD5E1),
                        width: 2,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: isTicked
                        ? const Icon(LucideIcons.check, size: 10, color: Colors.white)
                        : null,
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Text(
                  '${r.qty}x',
                  style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    color: isTicked ? const Color(0xFFCBD5E1) : const Color(0xFF0F172A),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(
                        TextSpan(
                          text: itemName.toUpperCase(),
                          children: [
                            if (showNew)
                              const WidgetSpan(
                                alignment: PlaceholderAlignment.middle,
                                child: Padding(
                                  padding: EdgeInsets.only(left: 6),
                                  child: _PulsingNewBadge(),
                                ),
                              ),
                          ],
                        ),
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          height: 1.25,
                          color: isTicked ? const Color(0xFFCBD5E1) : const Color(0xFF334155),
                          decoration: isTicked ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      if (roundTime.isNotEmpty)
                        Text(
                          roundTime,
                          style: const TextStyle(
                            fontSize: 8,
                            fontWeight: FontWeight.bold,
                            height: 1.25,
                            color: Color(0xFF94A3B8),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '₹${(unitPrice * r.qty).toInt()}',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  color: isTicked ? const Color(0xFFCBD5E1) : const Color(0xFF94A3B8),
                ),
              ),
              // ✕: single-round item → whole line; multi-round → newest round only.
              if (!_viewOnly && canRemove && (!r.isRound || (r.isLast && _canEditQty))) ...[
                const SizedBox(width: 4),
                InkWell(
                  onTap: () => _removeRound(order, item, r),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: Colors.red.shade50,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      LucideIcons.x,
                      size: 8,
                      color: Colors.red.shade400,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCardActionButtons(
    dynamic order,
    String status,
    bool isReady,
    bool isFullyServed,
    bool isPayLaterOrder,
    bool isRestaurant,
  ) {
    // Website: a pickup card has no kitchen status buttons; it shows
    // its payment section at every status until it is paid.
    if (isPickupOrder(order) && !isFullyServed && !isPayLaterOrder && _activeFilter != 'SERVED') {
      return _buildPickupPayment(order);
    }

    if (isReady && !isPayLaterOrder && _activeFilter != 'SERVED') {
      // Website: grid-cols-3 gap-1 (CASH / UPI / CARD) + grid-cols-2 (Pay Later / Split)
      void collect(String method) => isRestaurant
          ? _handleCollectAndServe(order, method)
          : _handleCollectEarly(order, method);
      final bool anyPaying = _paymentUpdating != null;

      return Column(
        children: [
          Row(
            children: [
              _webCardButton(
                label: _paymentUpdating == '${order['_id']}-CASH' ? '...' : 'CASH',
                bg: const Color(0xFFECFDF5),
                border: const Color(0xFFA7F3D0),
                fg: const Color(0xFF047857),
                onPressed: anyPaying ? null : () => collect('CASH'),
              ),
              const SizedBox(width: 4),
              _webCardButton(
                label: _paymentUpdating == '${order['_id']}-UPI' ? '...' : 'UPI',
                bg: const Color(0xFFEFF6FF),
                border: const Color(0xFFBFDBFE),
                fg: const Color(0xFF1D4ED8),
                onPressed: anyPaying ? null : () => collect('UPI'),
              ),
              const SizedBox(width: 4),
              _webCardButton(
                label: _paymentUpdating == '${order['_id']}-CARD' ? '...' : 'CARD',
                bg: const Color(0xFFFAF5FF),
                border: const Color(0xFFE9D5FF),
                fg: const Color(0xFF7E22CE),
                onPressed: anyPaying ? null : () => collect('CARD'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _webCardButton(
                label: _payLaterUpdating == order['_id'] ? 'SAVING...' : 'PAY LATER',
                bg: const Color(0xFFFFFBEB),
                border: const Color(0xFFFDE68A),
                fg: const Color(0xFFD97706),
                vertical: 6,
                letterSpacing: 1.6,
                onPressed: _payLaterUpdating == order['_id']
                    ? null
                    : () => _initiatePayLater(order),
              ),
              const SizedBox(width: 4),
              _webCardButton(
                label: '✂ SPLIT',
                bg: const Color(0xFFF5F3FF),
                border: const Color(0xFFDDD6FE),
                fg: const Color(0xFF7C3AED),
                vertical: 6,
                onPressed: () => setState(() => _splitTarget = order),
              ),
            ],
          ),
        ],
      );
    }

    if (!isReady && !isFullyServed && !isPayLaterOrder && _activeFilter != 'SERVED') {
      final String nextStatus = status == 'NEW'
          ? 'ACCEPTED'
          : status == 'ACCEPTED'
              ? 'PREPARING'
              : 'READY';
      final String buttonText = status == 'NEW'
          ? 'ACCEPT'
          : status == 'ACCEPTED'
              ? 'COOKING'
              : 'READY';
      final Color buttonBg = status == 'ACCEPTED'
          ? const Color(0xFFF97316)
          : const Color(0xFF0F172A);

      return SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          onPressed: _statusUpdating == order['_id']
              ? null
              : () => _updateStatus(order, nextStatus),
          style: ElevatedButton.styleFrom(
            backgroundColor: buttonBg,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 6),
            minimumSize: const Size(0, 28),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            elevation: 0,
          ),
          child: Text(
            _statusUpdating == order['_id'] ? '...' : buttonText,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 8,
              letterSpacing: 0.8,
            ),
          ),
        ),
      );
    }

    if (isFullyServed) {
      return Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF0FDF4),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFDCFCE7)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '✓ SERVED & PAID',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: const Color(0xFF16A34A),
                      letterSpacing: 1,
                    ),
                  ),
                  if (order['paymentMethod'] != null && order['paymentMethod'].toString().isNotEmpty)
                    Text(
                      'via ${order['paymentMethod']}',
                      style: TextStyle(
                        fontSize: 8.5,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF4ADE80),
                      ),
                    ),
                ],
              ),
            ),
            if (_canEditServed(order)) ...[
              _editServedButton(order, 13),
              SizedBox(width: 8),
            ],
            IconButton(
              icon: Icon(LucideIcons.printer, size: 16, color: const Color(0xFF16A34A)),
              onPressed: () => _printOrderBill(order),
              tooltip: 'Reprint Bill',
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(),
            ),
          ],
        ),
      );
    }

    if (isPayLaterOrder) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'COLLECT PAYMENT',
            style: TextStyle(
              fontSize: 8,
              fontWeight: FontWeight.w900,
              color: const Color(0xFFD97706),
              letterSpacing: 1,
            ),
          ),
          SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _clearPayLaterPayment(order, 'CASH'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber.shade50,
                    foregroundColor: Colors.amber.shade700,
                    padding: EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: Colors.amber.shade200),
                    ),
                    elevation: 0,
                  ),
                  child: Text(
                    _paymentUpdating == '${order['_id']}-CASH' ? '...' : 'CASH',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 9),
                  ),
                ),
              ),
              SizedBox(width: 6),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _clearPayLaterPayment(order, 'UPI'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber.shade50,
                    foregroundColor: Colors.amber.shade700,
                    padding: EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: Colors.amber.shade200),
                    ),
                    elevation: 0,
                  ),
                  child: Text(
                    _paymentUpdating == '${order['_id']}-UPI' ? '...' : 'UPI',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 9),
                  ),
                ),
              ),
              SizedBox(width: 6),
              Expanded(
                child: ElevatedButton(
                  onPressed: () => _clearPayLaterPayment(order, 'CARD'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.amber.shade50,
                    foregroundColor: Colors.amber.shade700,
                    padding: EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: Colors.amber.shade200),
                    ),
                    elevation: 0,
                  ),
                  child: Text(
                    _paymentUpdating == '${order['_id']}-CARD' ? '...' : 'CARD',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 9),
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildServedDateFilterBar() {
    final dateOptions = [
      {'key': 'all', 'label': 'All Time'},
      {'key': 'today', 'label': 'Today'},
      {'key': 'yesterday', 'label': 'Yesterday'},
      {'key': 'week', 'label': 'This Week'},
      {'key': 'custom', 'label': 'Custom'},
    ];

    return Container(
      margin: EdgeInsets.only(bottom: 16.h),
      padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16.r),
        border: Border.all(color: const Color(0xFFF1F5F9)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Text(
              'PERIOD',
              style: TextStyle(
                fontSize: 10.sp,
                fontWeight: FontWeight.w900,
                color: const Color(0xFF94A3B8),
                letterSpacing: 1.w,
              ),
            ),
            SizedBox(width: 12.w),
            ...dateOptions.map((opt) {
              final isSelected = _servedDateFilter == opt['key'];
              return Padding(
                padding: EdgeInsets.only(right: 8.w),
                child: InkWell(
                  onTap: () {
                    setState(() => _servedDateFilter = opt['key']!);
                    if (opt['key'] != 'custom') {
                      _fetchServedOrders(opt['key']!);
                    }
                  },
                  borderRadius: BorderRadius.circular(20.r),
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 6.h),
                    decoration: BoxDecoration(
                      color: isSelected ? const Color(0xFF0F172A) : Colors.white,
                      borderRadius: BorderRadius.circular(20.r),
                      border: Border.all(
                        color: isSelected ? const Color(0xFF0F172A) : const Color(0xFFE2E8F0),
                      ),
                    ),
                    child: Text(
                      opt['label']!,
                      style: TextStyle(
                        fontSize: 10.sp,
                        fontWeight: FontWeight.bold,
                        color: isSelected ? Colors.white : const Color(0xFF94A3B8),
                      ),
                    ),
                  ),
                ),
              );
            }),
            if (_servedDateFilter == 'custom') ...[
              SizedBox(width: 8.w),
              OutlinedButton(
                onPressed: () async {
                  final now = DateTime.now();
                  final picked = await showDateRangePicker(
                    context: context,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(now.year + 1),
                  );
                  if (picked != null) {
                    setState(() {
                      _customStart = picked.start.toIso8601String().substring(0, 10);
                      _customEnd = picked.end.toIso8601String().substring(0, 10);
                    });
                    _fetchServedOrders('custom', _customStart, _customEnd);
                  }
                },
                style: OutlinedButton.styleFrom(
                  padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
                  side: const BorderSide(color: Color(0xFFE2E8F0)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12.r),
                  ),
                ),
                child: Text(
                  _customStart.isNotEmpty && _customEnd.isNotEmpty
                      ? '$_customStart to $_customEnd'
                      : 'Pick Dates',
                  style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.bold, color: const Color(0xFF0F172A)),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildOrderCard(BuildContext context, dynamic order, dynamic authState) {
    final status = (order['status']?.toString() ?? 'NEW').toUpperCase();
    const isRestaurant = true;
    final isPayLaterOrder = order['paymentStatus'] == 'PAY_LATER';
    final isPickup = isPickupOrder(order);
    final isReady = status == 'READY';
    final isFullyServed = status == 'SERVED' && !isPayLaterOrder;

    double total = 0;
    final items = order['items'] ?? [];
    if (items is List) {
      for (var i in items) {
        if (i is! Map) continue;
        final itemData = i['item'];
        final price = num.tryParse(((itemData is Map ? itemData['branchPrice'] : null) ?? i['basePrice'] ?? 0).toString()) ?? 0;
        final qty = num.tryParse((i['quantity'] ?? 1).toString()) ?? 1;
        total += (price * qty);
      }
    }

    final Color stripeColor = status == 'NEW'
        ? const Color(0xFF60A5FA)
        : status == 'ACCEPTED'
            ? const Color(0xFF818CF8)
            : status == 'PREPARING'
                ? const Color(0xFFFB923C)
                : status == 'READY'
                    ? const Color(0xFFC084FC)
                    : const Color(0xFF4ADE80);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        // Website: rounded-2xl border-slate-100 shadow-sm
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isPayLaterOrder ? Colors.amber.shade200 : const Color(0xFFF1F5F9),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(10),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1. Top Stripe Bar (h-1)
          Container(
            height: 4,
            width: double.infinity,
            color: stripeColor,
          ),

          // 2. Card Header (px-3 pt-3 pb-2)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Badges wrap to a 2nd line on narrow cards instead of
                    // overflowing into the user / shift / delete icons.
                    Expanded(
                      child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _buildStatusBadge(status),
                        if (isPayLaterOrder) ...[
                          Container(
                            padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFFBEB),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: const Color(0xFFFDE68A)),
                            ),
                            child: Text(
                              'PAY LATER',
                              style: TextStyle(
                                fontSize: 8,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFFD97706),
                              ),
                            ),
                          ),
                        ],
                        if (isPickup && !isFullyServed) ...[
                          Container(
                            padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF5F3FF),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: const Color(0xFFDDD6FE)),
                            ),
                            child: Text(
                              'PICKUP',
                              style: TextStyle(
                                fontSize: 8,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFF7C3AED),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    ),
                    SizedBox(width: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () => setState(() => _viewDetails = order),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              LucideIcons.user,
                              size: 12,
                              color: const Color(0xFFCBD5E1),
                            ),
                          ),
                        ),
                        if (!isFullyServed && !isPayLaterOrder && _activeFilter != 'SERVED') ...[
                          SizedBox(width: 4),
                          InkWell(
                            onTap: () => setState(() {
                              _shiftingOrder = order;
                              _newTableValue = order['tableNumber']?.toString() ?? '';
                            }),
                            borderRadius: BorderRadius.circular(8),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                LucideIcons.moveRight,
                                size: 12,
                                color: const Color(0xFFCBD5E1),
                              ),
                            ),
                          ),
                        ],
                        if (_canDeleteOrders) ...[ // Operations-only managers cannot delete orders
                        SizedBox(width: 4),
                        InkWell(
                          onTap: () => _cancelOrder(order['_id'].toString()),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              LucideIcons.trash2,
                              size: 12,
                              color: const Color(0xFFCBD5E1),
                            ),
                          ),
                        ),
                        ],
                      ],
                    ),
                  ],
                ),
                SizedBox(height: 6),
                // ZOMATO / SWIGGY (Dyno) badge + sync state with the partner app
                if (order is Map && DynoOrderBadge.applies(order))
                  DynoOrderBadge(order: order),
                // Website: pickup and Pay Later cards are titled by customer name.
                if (!isPayLaterOrder && !isPickup)
                  RichText(
                    text: TextSpan(
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFF0F172A),
                      ),
                      children: [
                        TextSpan(
                          text: 'TABLE ${order['tableNumber'] ?? 'NA'}',
                        ),
                        if (order['tableAreaLabel'] != null && order['tableAreaLabel'].toString().isNotEmpty)
                          TextSpan(
                            text: ' (${order['tableAreaLabel']})',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: const Color(0xFF94A3B8),
                            ),
                          ),
                      ],
                    ),
                  )
                else
                  Text(
                    orTextFallback(order['customerName'], 'Guest'),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      color: const Color(0xFF0F172A),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                SizedBox(height: 2),
                Row(
                  children: [
                    Icon(
                      LucideIcons.clock,
                      size: 9,
                      color: const Color(0xFF94A3B8),
                    ),
                    SizedBox(width: 4),
                    Text(
                      _formatTime(order['createdAt']),
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF94A3B8),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          // 3. Items List (website: flex-grow, fills equal-height rows)
          Expanded(
           child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: const BoxDecoration(
              color: Color(0x80F8FAFC),
              border: Border.symmetric(
                horizontal: BorderSide(
                  color: Color(0xFFF1F5F9),
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                // No height cap: like the website, the item area grows with its rows
                // (add-on rounds are separate rows, a cap would hide them).
                ConstrainedBox(
                  constraints: const BoxConstraints(),
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (items is List)
                          for (int iIdx = 0; iIdx < items.length; iIdx++) ...[
                            _buildOrderItemRow(order, items[iIdx], isPayLaterOrder),
                            if (iIdx < items.length - 1) SizedBox(height: 6),
                          ],
                        // WHO EDITED this order (saved by the server after the password check)
                        if (order is Map) EditLogBox(editLog: order['editLog']),
                      ],
                    ),
                  ),
                ),
                if (!_viewOnly && !isFullyServed && !isPayLaterOrder && !isReady && _activeFilter != 'SERVED') ...[
                  SizedBox(height: 4),
                  CustomPaint(
                    painter: DashedRectPainter(
                      color: const Color(0xFFE2E8F0),
                      strokeWidth: 1,
                      gap: 4,
                      borderRadius: 12,
                    ),
                    child: InkWell(
                      onTap: () {
                        setState(() {
                          _appendTarget = {
                            'currentOrderId': order['_id'],
                            'customerName': orTextFallback(order['customerName'], 'Table ${order['tableNumber'] ?? 'Guest'}'),
                          };
                        });
                        _openMenuModal();
                      },
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        alignment: Alignment.center,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              LucideIcons.plus,
                              size: 10,
                              color: const Color(0xFF94A3B8),
                            ),
                            SizedBox(width: 4),
                            Text(
                              'ADD ITEMS',
                              style: TextStyle(
                                fontSize: 8,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFF94A3B8),
                                letterSpacing: 1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          ),

          // 4. Card Footer (px-3 py-3)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!isFullyServed) ...[
                  Builder(builder: (ctx) {
                    final stats = _getServedStats(order);
                    final done = stats.done;
                    final totalItems = stats.all;
                    if (done > 0 && totalItems > 0) {
                      return Padding(
                        padding: EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: done / totalItems,
                                  minHeight: 4,
                                  backgroundColor: const Color(0xFFF1F5F9),
                                  valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF10B981)),
                                ),
                              ),
                            ),
                            SizedBox(width: 8),
                            Text(
                              '$done/$totalItems served',
                              style: TextStyle(
                                fontSize: 8.5,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFF10B981),
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    return const SizedBox.shrink();
                  }),
                ],
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'TOTAL',
                      style: TextStyle(
                        fontSize: 8,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFFCBD5E1),
                        letterSpacing: 2,
                      ),
                    ),
                    Text(
                      '₹${total.toInt()}',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 8),
                _buildCardActionButtons(order, status, isReady, isFullyServed, isPayLaterOrder, isRestaurant),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPayLaterCustomerCard(BuildContext context, Map<String, dynamic> group) {
    final customerName = (group['customerName'] ?? 'Guest').toString();
    final double totalBill = (group['totalBill'] as num?)?.toDouble() ?? 0.0;
    final double totalPaid = (group['totalPaid'] as num?)?.toDouble() ?? 0.0;
    final double totalOwed = (group['totalOwed'] as num?)?.toDouble() ?? 0.0;
    final double totalDiscount = (group['totalDiscount'] as num?)?.toDouble() ?? 0.0;
    final double billBeforeDiscount = (group['billBeforeDiscount'] as num?)?.toDouble() ?? 0.0;
    final List<dynamic> orders = (group['orders'] is List) ? group['orders'] as List : [];
    final ctrl = _getPartialController(customerName);
    final isCollecting = _partialCollectingCustomer == customerName;
    const discountGreen = Color(0xFF16A34A);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24.r),
        border: Border.all(
          color: const Color(0xFFFDE68A), // amber-200
          width: 1.5.r,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(8),
            blurRadius: 10.r,
            offset: Offset(0, 4.h),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1. Header: Avatar + Customer Name + Orders Count + Pay Later Badge
          Padding(
            padding: EdgeInsets.all(14.r),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                 child: Row(
                  children: [
                    Container(
                      width: 38.r,
                      height: 38.r,
                      decoration: const BoxDecoration(
                        color: Color(0xFFFEF3C7), // amber-100
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        customerName.isNotEmpty ? customerName[0].toUpperCase() : 'G',
                        style: TextStyle(
                          fontSize: 16.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFFD97706), // amber-600
                        ),
                      ),
                    ),
                    SizedBox(width: 10.w),
                    Flexible(
                     child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          customerName.toUpperCase(),
                          style: TextStyle(
                            fontSize: 15.sp,
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF0F172A),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        SizedBox(height: 2.h),
                        Text(
                          '${orders.length} order${orders.length > 1 ? "s" : ""}',
                          style: TextStyle(
                            fontSize: 10.sp,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF94A3B8),
                          ),
                        ),
                      ],
                     ),
                    ),
                  ],
                 ),
                ),
                // Total discount given to this customer
                if (totalDiscount > 0) ...[
                  Container(
                    padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 5.h),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0FDF4), // green-50
                      borderRadius: BorderRadius.circular(20.r),
                      border: Border.all(color: const Color(0xFFBBF7D0)), // green-200
                    ),
                    child: Text(
                      '₹${inr(totalDiscount)} OFF',
                      style: TextStyle(
                        fontSize: 8.5.sp,
                        fontWeight: FontWeight.w900,
                        color: discountGreen,
                        letterSpacing: 0.5.w,
                      ),
                    ),
                  ),
                  SizedBox(width: 6.w),
                ],
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 5.h),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFBEB), // amber-50
                    borderRadius: BorderRadius.circular(20.r),
                    border: Border.all(color: const Color(0xFFFDE68A)), // amber-200
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        LucideIcons.alertCircle,
                        size: 11.sp,
                        color: const Color(0xFFD97706),
                      ),
                      SizedBox(width: 4.w),
                      Text(
                        'PAY LATER',
                        style: TextStyle(
                          fontSize: 8.5.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFFD97706),
                          letterSpacing: 0.5.w,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // 2. Orders list (slate-50 background)
          Container(
            padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 10.h),
            decoration: const BoxDecoration(
              color: Color(0xFFF8FAFC),
              border: Border.symmetric(
                horizontal: BorderSide(color: Color(0xFFF1F5F9)),
              ),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: 160.h),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (int ordIdx = 0; ordIdx < orders.length; ordIdx++) ...[
                      Builder(builder: (ctx) {
                        final order = orders[ordIdx];
                        final orderId = (order['_id'] ?? '').toString();
                        final last4 = orderId.length >= 4
                            ? orderId.substring(orderId.length - 4).toUpperCase()
                            : orderId.toUpperCase();
                        final orderItems = (order['items'] is List) ? order['items'] as List : [];

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  _formatDateTime(order['createdAt']),
                                  style: TextStyle(
                                    fontSize: 8.5.sp,
                                    fontWeight: FontWeight.w900,
                                    color: const Color(0xFF94A3B8),
                                    letterSpacing: 0.5.w,
                                  ),
                                ),
                                Row(
                                  children: [
                                    Text(
                                      '#$last4',
                                      style: TextStyle(
                                        fontSize: 8.5.sp,
                                        fontWeight: FontWeight.w900,
                                        color: const Color(0xFF94A3B8),
                                      ),
                                    ),
                                    if (_canDeleteOrders) ...[ // Operations-only managers cannot delete orders
                                    SizedBox(width: 6.w),
                                    InkWell(
                                      onTap: () => _cancelOrder(orderId),
                                      borderRadius: BorderRadius.circular(6.r),
                                      child: Padding(
                                        padding: EdgeInsets.all(2.r),
                                        child: Icon(
                                          LucideIcons.trash2,
                                          size: 12.sp,
                                          color: const Color(0xFFCBD5E1),
                                        ),
                                      ),
                                    ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                            SizedBox(height: 6.h),
                            for (var item in orderItems) ...[
                              Builder(builder: (ctx) {
                                final itemData = item is Map ? item['item'] : null;
                                final itemName = (itemData is Map ? itemData['branchName'] : null) ?? (item is Map ? item['name'] : '') ?? '';
                                final itemPrice = num.tryParse(((itemData is Map ? itemData['branchPrice'] : null) ?? (item is Map ? item['basePrice'] : null) ?? 0).toString()) ?? 0;
                                final qty = num.tryParse(((item is Map ? item['quantity'] : null) ?? 1).toString()) ?? 1;
                                final price = itemPrice * qty;

                                return Padding(
                                  padding: EdgeInsets.only(bottom: 4.h),
                                  child: Row(
                                    children: [
                                      Container(
                                        padding: EdgeInsets.symmetric(horizontal: 5.w, vertical: 2.h),
                                        decoration: BoxDecoration(
                                          color: Colors.white,
                                          borderRadius: BorderRadius.circular(6.r),
                                          border: Border.all(color: const Color(0xFFE2E8F0)),
                                        ),
                                        child: Text(
                                          '${qty}x',
                                          style: TextStyle(
                                            fontSize: 9.sp,
                                            fontWeight: FontWeight.w900,
                                            color: const Color(0xFF0F172A),
                                          ),
                                        ),
                                      ),
                                      SizedBox(width: 6.w),
                                      Expanded(
                                        child: Text(
                                          itemName.toString().toUpperCase(),
                                          style: TextStyle(
                                            fontSize: 10.sp,
                                            fontWeight: FontWeight.bold,
                                            color: const Color(0xFF334155),
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      Text(
                                        '₹${price.toInt()}',
                                        style: TextStyle(
                                          fontSize: 10.sp,
                                          fontWeight: FontWeight.bold,
                                          color: const Color(0xFF94A3B8),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }),
                            ],
                            // Discount saved on this order
                            if (orderDiscountAmount(order) > 0)
                              Padding(
                                padding: EdgeInsets.only(bottom: 4.h),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        'DISCOUNT · ${discountLabel(order['discount']).toUpperCase()}',
                                        style: TextStyle(
                                          fontSize: 8.5.sp,
                                          fontWeight: FontWeight.w900,
                                          color: discountGreen,
                                          letterSpacing: 0.5.w,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    Text(
                                      '−₹${inr(orderDiscountAmount(order))}',
                                      style: TextStyle(
                                        fontSize: 10.sp,
                                        fontWeight: FontWeight.w900,
                                        color: discountGreen,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            // Order payable, when GST and/or a discount make it differ from the item lines
                            if ((numOf(order['orderTotal']) - orderItemsSum(order)).abs() > 0.009)
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      'ORDER TOTAL',
                                      style: TextStyle(
                                        fontSize: 8.5.sp,
                                        fontWeight: FontWeight.w900,
                                        color: const Color(0xFF94A3B8),
                                        letterSpacing: 0.5.w,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    '₹${inr(numOf(order['orderTotal']))}',
                                    style: TextStyle(
                                      fontSize: 10.sp,
                                      fontWeight: FontWeight.w900,
                                      color: const Color(0xFF0F172A),
                                    ),
                                  ),
                                ],
                              ),
                            if (ordIdx < orders.length - 1)
                              Padding(
                                padding: EdgeInsets.symmetric(vertical: 6.h),
                                child: Divider(height: 1.h, color: const Color(0xFFE2E8F0)),
                              ),
                          ],
                        );
                      }),
                    ],
                  ],
                ),
              ),
            ),
          ),

          // 3. Card Footer: Total Bill + Already Paid/Still Owes + Collect Partial + Settle All
          Padding(
            padding: EdgeInsets.all(14.r),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Bill (incl. GST) − Discount = Total Bill, so the card adds up
                if (totalDiscount > 0) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        _userField('gstEnabled') == true ? 'BILL (INCL. GST)' : 'BILL',
                        style: TextStyle(
                          fontSize: 8.5.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFF94A3B8),
                          letterSpacing: 1.w,
                        ),
                      ),
                      Text(
                        '₹${inr(billBeforeDiscount)}',
                        style: TextStyle(
                          fontSize: 12.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFF334155),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 4.h),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'DISCOUNT',
                        style: TextStyle(
                          fontSize: 8.5.sp,
                          fontWeight: FontWeight.w900,
                          color: discountGreen,
                          letterSpacing: 1.w,
                        ),
                      ),
                      Text(
                        '−₹${inr(totalDiscount)}',
                        style: TextStyle(
                          fontSize: 12.sp,
                          fontWeight: FontWeight.w900,
                          color: discountGreen,
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 6.h),
                    child: Divider(height: 1.h, color: const Color(0xFFE2E8F0)),
                  ),
                ],
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'TOTAL BILL',
                      style: TextStyle(
                        fontSize: 8.5.sp,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFFCBD5E1),
                        letterSpacing: 2.w,
                      ),
                    ),
                    Text(
                      '₹${inr(totalBill)}',
                      style: TextStyle(
                        fontSize: 20.sp,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                  ],
                ),

                if (totalPaid > 0) ...[
                  SizedBox(height: 8.h),
                  Container(
                    padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 6.h),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFBEB), // amber-50
                      borderRadius: BorderRadius.circular(10.r),
                      border: Border.all(color: const Color(0xFFFEF3C7)), // amber-100
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'ALREADY PAID',
                              style: TextStyle(
                                fontSize: 8.sp,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFF16A34A),
                                letterSpacing: 0.5.w,
                              ),
                            ),
                            SizedBox(height: 1.h),
                            Text(
                              '₹${inr(totalPaid)}',
                              style: TextStyle(
                                fontSize: 12.sp,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFF16A34A),
                              ),
                            ),
                          ],
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              'STILL OWES',
                              style: TextStyle(
                                fontSize: 8.sp,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFFD97706),
                                letterSpacing: 0.5.w,
                              ),
                            ),
                            SizedBox(height: 1.h),
                            Text(
                              '₹${inr(totalOwed)}',
                              style: TextStyle(
                                fontSize: 12.sp,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFFD97706),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],

                SizedBox(height: 10.h),

                // Collect Partial Payment Container
                Container(
                  padding: EdgeInsets.all(10.r),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14.r),
                    border: Border.all(
                      color: const Color(0xFFFEF3C7),
                      width: 1.5.r,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'COLLECT PARTIAL PAYMENT',
                        style: TextStyle(
                          fontSize: 8.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFF94A3B8),
                          letterSpacing: 1.w,
                        ),
                      ),
                      SizedBox(height: 6.h),
                      Container(
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(10.r),
                          border: Border.all(color: const Color(0xFFF1F5F9)),
                        ),
                        child: TextField(
                          controller: ctrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, color: const Color(0xFF0F172A)),
                          decoration: InputDecoration(
                            hintText: 'Up to ₹${inr(totalOwed)}',
                            hintStyle: TextStyle(
                              fontSize: 11.sp,
                              fontWeight: FontWeight.w500,
                              color: const Color(0xFF94A3B8),
                            ),
                            prefixIcon: Icon(
                              Icons.currency_rupee,
                              size: 13.sp,
                              color: const Color(0xFF94A3B8),
                            ),
                            prefixIconConstraints: BoxConstraints(minWidth: 28.w),
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.symmetric(vertical: 8.h, horizontal: 8.w),
                            isDense: true,
                          ),
                        ),
                      ),
                      SizedBox(height: 6.h),
                      Row(
                        children: ['CASH', 'UPI', 'CARD'].map((m) {
                          return Expanded(
                            child: Padding(
                              padding: EdgeInsets.symmetric(horizontal: 2.w),
                              child: ElevatedButton(
                                onPressed: isCollecting ? null : () => _handleCollectPartialPayLater(group, m),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF0F172A),
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  padding: EdgeInsets.symmetric(vertical: 7.h),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8.r),
                                  ),
                                ),
                                child: Text(
                                  isCollecting ? '...' : m,
                                  style: TextStyle(
                                    fontSize: 8.5.sp,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 0.5.w,
                                  ),
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                ),

                SizedBox(height: 10.h),

                // Settle All Pick Method
                Text(
                  'SETTLE ALL — PICK METHOD',
                  style: TextStyle(
                    fontSize: 8.sp,
                    fontWeight: FontWeight.w900,
                    color: const Color(0xFFD97706),
                    letterSpacing: 1.w,
                  ),
                ),
                SizedBox(height: 6.h),
                Row(
                  children: ['CASH', 'UPI', 'CARD'].map((m) {
                    final isBusy = _paymentUpdating != null;
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.symmetric(horizontal: 2.w),
                        child: OutlinedButton(
                          onPressed: isBusy ? null : () => _handleSettleAllPayLater(group, m),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: const Color(0xFFFFFBEB),
                            foregroundColor: const Color(0xFFB45309),
                            side: const BorderSide(color: Color(0xFFFDE68A)),
                            elevation: 0,
                            padding: EdgeInsets.symmetric(vertical: 9.h),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10.r),
                            ),
                          ),
                          child: Text(
                            m,
                            style: TextStyle(
                              fontSize: 9.sp,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 0.5.w,
                            ),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authProvider);
    final rawUser = authState.user;
    final rawUserData = (rawUser != null && rawUser['data'] is Map) ? rawUser['data'] : (rawUser ?? {});
    final bool isFoodTruck = (rawUserData['businessType'] ?? rawUser?['businessType'] ?? '') == 'FOOD_TRUCK';
    final String? voiceRestaurantId =
        (rawUserData['restaurantId'] ?? rawUser?['restaurantId'])?.toString();

    // Reactive: If user just loaded, initialize data
    if (authState.user != null && _socket == null && !_isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _initRoleAndData();
      });
    }

    final isMobile = !Responsive.useDesktopLayout(context);

    if (_activeFilter == 'LIVE') {
      _activeFilter = 'All';
    }

    final String activeTab = (isFoodTruck && _activeFilter == 'All') ? 'LIVE' : _activeFilter;
    final bool isServedTab = activeTab == 'SERVED';
    final bool isPayLaterTab = activeTab == 'PAY_LATER';
    final bool isLiveTab = activeTab == 'LIVE' || activeTab == 'All';
    
    final List<Map<String, dynamic>> groupedPayLater = isPayLaterTab ? _getGroupedPayLaterOrders() : [];

    List<dynamic> displayList;
    if (_activeFilter == 'SERVED') {
      displayList = _servedOrders;
    } else if (_activeFilter == 'PAY_LATER') {
      displayList = _payLaterOrders;
    } else if (_activeFilter == 'All') {
      displayList = _orders
          .where((o) =>
              o is Map &&
              o['status'] != 'CANCELLED' &&
              (o['status'] != 'SERVED' ||
                  _pendingCheckoutIds.contains(o['_id'].toString())) &&
              o['paymentStatus'] != 'PAY_LATER')
          .toList();
    } else {
      displayList = _orders
          .where((o) =>
              o is Map &&
              o['status'] != 'CANCELLED' &&
              o['status'] == _activeFilter &&
              o['paymentStatus'] != 'PAY_LATER')
          .toList();
    }

    displayList = displayList
        .where((o) => o is Map && o['status'] != 'CANCELLED')
        .toList();

    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      displayList = displayList.where((o) {
        if (o is! Map) return false;
        final name = (o['customerName'] ?? '').toString().toLowerCase();
        final table = (o['tableNumber'] ?? '').toString().toLowerCase();
        final id = (o['_id'] ?? '').toString().toLowerCase();
        return name.contains(q) ||
            table.contains(q) ||
            (id.length >= 4 && id.substring(id.length - 4).contains(q));
      }).toList();
    }

    // Food truck live list — all non-cancelled live orders (includes served-but-paid)
    List<dynamic> foodTruckLiveList = _orders
        .where((o) => o is Map && o['status'] != 'CANCELLED')
        .toList();
    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.trim().toLowerCase();
      foodTruckLiveList = foodTruckLiveList.where((o) {
        if (o is! Map) return false;
        final name = (o['customerName'] ?? '').toString().toLowerCase();
        final id = (o['_id'] ?? '').toString().toLowerCase();
        return name.contains(q) ||
            (id.length >= 4 && id.substring(id.length - 4).contains(q));
      }).toList();
    }

    final filters = isFoodTruck 
      ? ["LIVE", "SERVED", "PAY_LATER"]
      : [
          "All",
          "NEW",
          "ACCEPTED",
          "PREPARING",
          "READY",
          "SERVED",
          "PAY_LATER"
        ];
    
    
    final List<dynamic> currentList = isPayLaterTab 
        ? groupedPayLater 
        : (isLiveTab && isFoodTruck) 
            ? foodTruckLiveList 
            : displayList;

    final topSelling = _getTopSelling();

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: const Color(0xFFFDFCF8),
      body: Stack(
        children: [
          CustomScrollView(
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  isMobile ? 16.0.w : 24.0.w,
                  isMobile ? 16.0.h : 24.0.h,
                  isMobile ? 16.0.w : 24.0.w,
                  0,
                ),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // HEADER
                      if (isMobile)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 10.r,
                                  height: 10.r,
                                  decoration: const BoxDecoration(
                                    color: Color(0xFFF97316),
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                SizedBox(width: 8.w),
                                RichText(
                                  text: TextSpan(
                                    style: TextStyle(
                                      fontSize: 24.sp,
                                      fontWeight: FontWeight.w900,
                                      color: const Color(0xFF0F172A),
                                    ),
                                    children: const [
                                      TextSpan(text: 'LIVE '),
                                      TextSpan(
                                        text: 'ORDERS',
                                        style: TextStyle(
                                          color: Color(0xFFEA580C),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const Spacer(),
                                IconButton(
                                  icon: Icon(
                                    LucideIcons.externalLink,
                                    color: const Color(0xFFEA580C),
                                    size: 20.sp,
                                  ),
                                  onPressed: () {
                                    final resId = ref
                                        .read(authProvider)
                                        .user?['restaurantId'];
                                    if (resId != null) context.push('/$resId');
                                  },
                                ),
                              ],
                            ),
                            Text(
                              'KITCHEN COMMAND CENTER',
                              style: TextStyle(
                                fontSize: 10.sp,
                                fontWeight: FontWeight.bold,
                                color: const Color(0xFF64748B),
                                letterSpacing: 2.w,
                              ),
                            ),
                            SizedBox(height: 16.h),
                            Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(12.r),
                                      border: Border.all(
                                        color: const Color(0xFFE2E8F0),
                                      ),
                                    ),
                                    child: TextField(
                                      onChanged: (val) =>
                                          setState(() => _searchQuery = val),
                                      decoration: InputDecoration(
                                        hintText: 'Search name or table...',
                                        hintStyle: TextStyle(
                                          color: const Color(0xFF94A3B8),
                                          fontSize: 13.sp,
                                        ),
                                        prefixIcon: Icon(
                                          LucideIcons.search,
                                          size: 18.sp,
                                          color: const Color(0xFF94A3B8),
                                        ),
                                        border: InputBorder.none,
                                        contentPadding: EdgeInsets.symmetric(
                                          vertical: 14.h,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                if (isFoodTruck && !_viewOnly) ...[
                                  // Website: <VoiceOrderButton> next to Create Order
                                  SizedBox(width: 8.w),
                                  VoiceOrderButton(
                                    restaurantId: voiceRestaurantId,
                                    onOrderPlaced: _fetchOrders,
                                    compact: true,
                                  ),
                                  SizedBox(width: 8.w),
                                  ElevatedButton.icon(
                                    onPressed: () {
                                      setState(() => _appendTarget = null);
                                      _openMenuModal();
                                    },
                                    icon: Icon(LucideIcons.plus, size: 16.sp),
                                    label: Text(
                                      'CREATE ORDER',
                                      style: TextStyle(
                                        fontSize: 10.sp,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF0F172A),
                                      foregroundColor: Colors.white,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          12.r,
                                        ),
                                      ),
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 16.w,
                                        vertical: 14.h,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        )
                      else
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      width: 10.r,
                                      height: 10.r,
                                      decoration: const BoxDecoration(
                                        color: Color(0xFFF97316),
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    SizedBox(width: 8.w),
                                    RichText(
                                      text: TextSpan(
                                        style: TextStyle(
                                          fontSize: 28.sp,
                                          fontWeight: FontWeight.w900,
                                          color: const Color(0xFF0F172A),
                                        ),
                                        children: const [
                                          TextSpan(text: 'LIVE '),
                                          TextSpan(
                                            text: 'ORDERS',
                                            style: TextStyle(
                                              color: Color(0xFFEA580C),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                Text(
                                  'KITCHEN COMMAND CENTER',
                                  style: TextStyle(
                                    fontSize: 10.sp,
                                    fontWeight: FontWeight.bold,
                                    color: const Color(0xFF64748B),
                                    letterSpacing: 2.w,
                                  ),
                                ),
                              ],
                            ),
                            Row(
                              children: [
                                TextButton.icon(
                                  onPressed: () {
                                    final resId = ref
                                        .read(authProvider)
                                        .user?['restaurantId'];
                                    if (resId != null) context.push('/$resId');
                                  },
                                  icon: Icon(
                                    LucideIcons.externalLink,
                                    size: 16.sp,
                                  ),
                                  label: Text(
                                    'Live Menu',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      fontSize: 12.sp,
                                    ),
                                  ),
                                  style: TextButton.styleFrom(
                                    foregroundColor: const Color(0xFFEA580C),
                                  ),
                                ),
                                SizedBox(width: 16.w),
                                Container(
                                  // Website: w-64 py-2.5 rounded-xl border-slate-200
                                  width: 256,
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: const Color(0xFFE2E8F0),
                                    ),
                                  ),
                                  child: TextField(
                                    onChanged: (val) =>
                                        setState(() => _searchQuery = val),
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    decoration: const InputDecoration(
                                      isDense: true,
                                      hintText: 'Search name or table...',
                                      hintStyle: TextStyle(
                                        color: Color(0xFF94A3B8),
                                        fontSize: 14,
                                        fontWeight: FontWeight.w500,
                                      ),
                                      prefixIcon: Icon(
                                        LucideIcons.search,
                                        size: 18,
                                        color: Color(0xFF94A3B8),
                                      ),
                                      prefixIconConstraints: BoxConstraints(
                                        minWidth: 40,
                                      ),
                                      border: InputBorder.none,
                                      contentPadding: EdgeInsets.symmetric(
                                        vertical: 10,
                                      ),
                                    ),
                                  ),
                                ),
                                if (isFoodTruck && !_viewOnly) ...[
                                  // Website: <VoiceOrderButton> next to Create Order
                                  SizedBox(width: 12.w),
                                  VoiceOrderButton(
                                    restaurantId: voiceRestaurantId,
                                    onOrderPlaced: _fetchOrders,
                                  ),
                                  SizedBox(width: 12.w),
                                  ElevatedButton.icon(
                                    onPressed: () {
                                      setState(() => _appendTarget = null);
                                      _openMenuModal();
                                    },
                                    icon: Icon(LucideIcons.plus, size: 16.sp),
                                    label: Text(
                                      'CREATE ORDER',
                                      style: TextStyle(
                                        fontSize: 12.sp,
                                        fontWeight: FontWeight.w900,
                                      ),
                                    ),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: const Color(0xFF0F172A),
                                      foregroundColor: Colors.white,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          12.r,
                                        ),
                                      ),
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 20.w,
                                        vertical: 16.h,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      SizedBox(height: 24.h),

                      // FILTERS
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: filters.map((f) {
                            final isActive = activeTab == f;
                            final int count;
                            if (f == "LIVE") {
                              count = foodTruckLiveList.length;
                            } else if (f == "All") {
                              count = _orders.where((o) =>
                                  o is Map &&
                                  o['status'] != 'CANCELLED' &&
                                  (o['status'] != 'SERVED' || _pendingCheckoutIds.contains(o['_id'].toString())) &&
                                  o['paymentStatus'] != 'PAY_LATER').length;
                            } else if (f == "SERVED") {
                              count = _servedOrders.length;
                            } else if (f == "PAY_LATER") {
                              count = _payLaterOrders.length;
                            } else {
                              count = _orders.where((o) =>
                                  o is Map &&
                                  o['status'] != 'CANCELLED' &&
                                  o['status'] == f &&
                                  o['paymentStatus'] != 'PAY_LATER').length;
                            }

                            final String label = f == "All"
                                ? "ALL"
                                : f == "PREPARING"
                                    ? "COOKING"
                                    : f == "PAY_LATER"
                                        ? "PAY LATER"
                                        : f;

                            final isPayLater = f == "PAY_LATER";
                            final Color bgColor = isActive
                                ? (isPayLater ? const Color(0xFFFBBF24) : const Color(0xFF0F172A))
                                : Colors.white;
                            final Color borderColor = isActive
                                ? (isPayLater ? const Color(0xFFFBBF24) : const Color(0xFF0F172A))
                                : const Color(0xFFE2E8F0);
                            final Color textColor = isActive
                                ? (isPayLater ? const Color(0xFF0F172A) : Colors.white)
                                : const Color(0xFF94A3B8);
                            final Color badgeBg = isActive
                                ? (isPayLater ? const Color(0xFFD97706) : const Color(0xFFF97316))
                                : const Color(0xFFF1F5F9);
                            final Color badgeText = isActive
                                ? Colors.white
                                : const Color(0xFF64748B);

                            return Padding(
                              padding: EdgeInsets.only(right: 8.0.w),
                              child: InkWell(
                                onTap: () => _onFilterChanged(f),
                                borderRadius: BorderRadius.circular(24.r),
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 18.w,
                                    vertical: 9.h,
                                  ),
                                  decoration: BoxDecoration(
                                    color: bgColor,
                                    borderRadius: BorderRadius.circular(24.r),
                                    border: Border.all(color: borderColor),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        label,
                                        style: TextStyle(
                                          fontSize: 11.sp,
                                          fontWeight: FontWeight.w900,
                                          letterSpacing: 0.5.w,
                                          color: textColor,
                                        ),
                                      ),
                                      SizedBox(width: 8.w),
                                      Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: 6.w,
                                          vertical: 2.h,
                                        ),
                                        decoration: BoxDecoration(
                                          color: badgeBg,
                                          borderRadius: BorderRadius.circular(6.r),
                                        ),
                                        child: Text(
                                          '$count',
                                          style: TextStyle(
                                            fontSize: 9.sp,
                                            fontWeight: FontWeight.w900,
                                            color: badgeText,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      SizedBox(height: 16.h),

                      // SERVED PERIOD FILTER BAR
                      if (isServedTab) ...[
                        _buildServedDateFilterBar(),
                      ],

                      // TOP SELLING ITEMS
                      if (isServedTab && topSelling.isNotEmpty)
                        Container(
                          margin: EdgeInsets.only(bottom: 24.h),
                          padding: EdgeInsets.all(32.r),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0F172A),
                            borderRadius: BorderRadius.circular(40.r),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withAlpha(50),
                                blurRadius: 20.r,
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    LucideIcons.trendingUp,
                                    color: Colors.greenAccent,
                                    size: 20.sp,
                                  ),
                                  SizedBox(width: 12.w),
                                  Text(
                                    'TOP SELLING ITEMS',
                                    style: TextStyle(
                                      color: Colors.grey,
                                      fontSize: 12.sp,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 3.w,
                                    ),
                                  ),
                                ],
                              ),
                              SizedBox(height: 24.h),
                              LayoutBuilder(
                                builder: (ctx, consts) {
                                  int crossCount = consts.maxWidth < 600
                                      ? 1
                                      : consts.maxWidth < 900
                                      ? 2
                                      : 4;
                                  return GridView.builder(
                                    shrinkWrap: true,
                                    physics:
                                        const NeverScrollableScrollPhysics(),
                                    gridDelegate:
                                        SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: crossCount,
                                          crossAxisSpacing: 16.w,
                                          mainAxisSpacing: 16.h,
                                          mainAxisExtent: 85,
                                        ),
                                    itemCount: topSelling.length,
                                    itemBuilder: (ctx, idx) {
                                      final Map<String, dynamic> item =
                                          topSelling[idx];
                                      return Container(
                                        padding: EdgeInsets.all(20.r),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withAlpha(15),
                                          borderRadius: BorderRadius.circular(
                                            24.r,
                                          ),
                                          border: Border.all(
                                            color: Colors.white.withAlpha(25),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  Text(
                                                    'RANK #${idx + 1}',
                                                    style: TextStyle(
                                                      color: Colors.greenAccent,
                                                      fontSize: 10.sp,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                    ),
                                                  ),
                                                  SizedBox(height: 4.h),
                                                  Text(
                                                    item['name'],
                                                    style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 14.sp,
                                                      fontWeight:
                                                          FontWeight.w900,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.end,
                                              children: [
                                                Text(
                                                  "${item['totalQty']}",
                                                  style: TextStyle(
                                                    color: Colors.white,
                                                    fontSize: 24.sp,
                                                    fontWeight: FontWeight.w900,
                                                  ),
                                                ),
                                                Text(
                                                  'SOLD',
                                                  style: TextStyle(
                                                    color: Colors.grey,
                                                    fontSize: 9.sp,
                                                    fontWeight: FontWeight.bold,
                                                    letterSpacing: 1.w,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  );
                                },
                              ),
                            ],
                          ),
                        ),

                      // PAY LATER PENDING BANNER
                      if (isPayLaterTab && _payLaterOrders.isNotEmpty)
                        Container(
                          margin: EdgeInsets.only(top: 16.h, bottom: 8.h),
                          padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
                          decoration: BoxDecoration(
                            color: const Color(0xFFFFFBEB),
                            borderRadius: BorderRadius.circular(20.r),
                            border: Border.all(color: const Color(0xFFFDE68A)),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.alertCircle,
                                size: 18.sp,
                                color: const Color(0xFFD97706),
                              ),
                              SizedBox(width: 12.w),
                              Expanded(
                                child: Text(
                                  '${_payLaterOrders.length} ORDER${_payLaterOrders.length > 1 ? "S" : ""} PENDING PAYMENT — COLLECT WHEN CUSTOMER RETURNS',
                                  style: TextStyle(
                                    fontSize: 11.sp,
                                    fontWeight: FontWeight.w900,
                                    color: const Color(0xFFB45309),
                                    letterSpacing: 0.5.w,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                      // Close the main Column's children
                    ],
                  ), // Close main Column
                ), // Close SliverToBoxAdapter
              ), // Close SliverPadding
              // GRID SLIVER
              _isLoading && _orders.isEmpty
                  ? SliverFillRemaining(
                      child: const Center(
                        child: CircularProgressIndicator(color: Colors.orange),
                      ),
                    )
                  : currentList.isEmpty
                  ? SliverFillRemaining(
                      child: Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              padding: EdgeInsets.all(24.r),
                              decoration: BoxDecoration(
                                color: isPayLaterTab ? const Color(0xFFFFFBEB) : Colors.orange.shade50,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                isPayLaterTab ? LucideIcons.alertCircle : LucideIcons.utensilsCrossed,
                                size: 40.sp,
                                color: isPayLaterTab ? const Color(0xFFFDE68A) : Colors.orange.shade200,
                              ),
                            ),
                            SizedBox(height: 16.h),
                            Text(
                              isPayLaterTab
                                  ? 'NO PAY LATER ORDERS'
                                  : 'NO ACTIVE ORDERS',
                              style: TextStyle(
                                fontSize: 20.sp,
                                fontWeight: FontWeight.w900,
                                color: const Color(0xFF0F172A),
                              ),
                            ),
                            SizedBox(height: 8.h),
                            Text(
                              isPayLaterTab
                                  ? 'All customers are settled up! 🎉'
                                  : (activeTab == 'All' || activeTab == 'LIVE')
                                  ? 'Kitchen is quiet... Maybe the chef is taking a nap? 💤'
                                  : 'No orders in $activeTab stage.',
                              style: TextStyle(
                                fontSize: 12.sp,
                                fontWeight: FontWeight.bold,
                                color: isPayLaterTab ? const Color(0xFF94A3B8) : Colors.grey,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        isMobile ? 16.0.w : 24.0.w,
                        0,
                        isMobile ? 16.0.w : 24.0.w,
                        isMobile ? 16.0.h : 24.0.h,
                      ),
                      sliver: isMobile && isPayLaterTab
                          ? SliverList(
                              delegate: SliverChildBuilderDelegate(
                                (context, index) {
                                  if (isPayLaterTab) {
                                    return Padding(
                                      padding: EdgeInsets.only(bottom: 24.h),
                                      child: _buildPayLaterCustomerCard(context, groupedPayLater[index]),
                                    );
                                  }
                                  final order = currentList[index];
                                  if (order is! Map) return const SizedBox.shrink();
                                  return Padding(
                                    padding: EdgeInsets.only(bottom: 24.h),
                                    child: isFoodTruck
                                        ? _buildFoodTruckOrderCard(context, order)
                                        : _buildOrderCard(context, order, authState),
                                  );
                                },
                                childCount: currentList.length,
                              ),
                            )
                          // Cards are laid out in rows (like the website's CSS
                          // grid): every card in a row gets the row's height.
                          : SliverLayoutBuilder(
                              builder: (context, sliverConstraints) {
                                final screenW = MediaQuery.sizeOf(context).width;
                                final double gap = isPayLaterTab ? 24 : (screenW < 768 ? 12 : 16);
                                // Pay-later: website grid-cols-1 sm:2 lg:3.
                                // Orders: website cards are ~190–260px wide
                                // (grid-cols-2 … 2xl:5), so fit as many
                                // columns of ≥190px as the space allows.
                                // Restaurant cards: website grid-cols-1 below
                                // sm, so a phone too narrow for two ≥190px
                                // cards shows ONE column (two ~160px columns
                                // broke item names mid-word). Food-truck cards
                                // keep the website's 2 columns on phones.
                                final int columns = isPayLaterTab
                                    ? (screenW < 640 ? 1 : screenW < 1024 ? 2 : 3)
                                    : ((sliverConstraints.crossAxisExtent + gap) / (190 + gap))
                                        .floor()
                                        .clamp(isFoodTruck ? 2 : 1, 5);
                                // Equal-height rows only for restaurant order
                                // cards (their item section flex-grows).
                                final bool equalHeight = !isPayLaterTab && !isFoodTruck;
                                final rowCount =
                                    (currentList.length / columns).ceil();

                                Widget buildCard(int index) {
                                  if (isPayLaterTab) {
                                    return _buildPayLaterCustomerCard(context, groupedPayLater[index]);
                                  }
                                  final order = currentList[index];
                                  if (order is! Map) return const SizedBox.shrink();
                                  return isFoodTruck
                                      ? _buildFoodTruckOrderCard(context, order)
                                      : _buildOrderCard(context, order, authState);
                                }

                                return SliverList(
                                  delegate: SliverChildBuilderDelegate(
                                    (context, row) {
                                      final rowWidget = Row(
                                        crossAxisAlignment: equalHeight
                                            ? CrossAxisAlignment.stretch
                                            : CrossAxisAlignment.start,
                                        children: [
                                          for (int col = 0; col < columns; col++) ...[
                                            if (col > 0) SizedBox(width: gap),
                                            Expanded(
                                              child: row * columns + col < currentList.length
                                                  ? buildCard(row * columns + col)
                                                  : const SizedBox.shrink(),
                                            ),
                                          ],
                                        ],
                                      );
                                      return Padding(
                                        padding: EdgeInsets.only(bottom: gap),
                                        child: equalHeight
                                            ? IntrinsicHeight(child: rowWidget)
                                            : rowWidget,
                                      );
                                    },
                                    childCount: rowCount,
                                  ),
                                );
                              },
                            ),
                    ),
            ],
          ),

          // Modals Overlay
          if (_shiftingOrder != null) _buildShiftModal(),
          if (_viewDetails != null) _buildDetailsModal(),
          if (_paymentModal) _buildPaymentModal(),
          if (_payLaterTarget != null) _buildPayLaterModal(),
          if (_discountTargetId != null) _buildDiscountModal(),
          if (_splitTarget != null) _buildSplitPaymentModal(),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // FOOD TRUCK CARD HELPERS
  // ─────────────────────────────────────────────────────────────

  Widget _buildFoodTruckItemRow(dynamic order, dynamic item) {
    if (item is! Map) return const SizedBox.shrink();
    final itemData = item['item'];
    final itemName = (itemData is Map ? itemData['branchName'] : null) ?? item['name'] ?? '';
    final itemPrice = num.tryParse(((itemData is Map ? itemData['branchPrice'] : null) ?? item['basePrice'] ?? 0).toString()) ?? 0;
    final qty = num.tryParse((item['quantity'] ?? 1).toString()) ?? 1;
    final price = itemPrice * qty;

    final canRemove = order['status'] != 'SERVED' &&
        order['status'] != 'CANCELLED' &&
        order['paymentStatus'] != 'PAID' &&
        _activeFilter != 'SERVED';

    final note = (item['note'] ??
            item['notes'] ??
            item['instruction'] ??
            item['instructions'] ??
            item['specialInstructions'] ??
            (item['item'] is Map
                ? (item['item']['note'] ?? item['item']['notes'] ?? item['item']['instruction'])
                : null) ??
            '')
        .toString()
        .trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.symmetric(horizontal: 6.w, vertical: 2.h),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(6.r),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Text(
                '${qty}x',
                style: TextStyle(
                  fontSize: 10.sp,
                  fontWeight: FontWeight.w900,
                  color: const Color(0xFF0F172A),
                ),
              ),
            ),
            SizedBox(width: 8.w),
            Expanded(
              child: Text(
                itemName.toString().toUpperCase(),
                style: TextStyle(
                  fontSize: 10.5.sp,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF334155),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text(
              '₹${price.toInt()}',
              style: TextStyle(
                fontSize: 10.5.sp,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF94A3B8),
              ),
            ),
            if (!_viewOnly && canRemove) ...[
              SizedBox(width: 6.w),
              InkWell(
                onTap: () {
                  _removeItemFromOrder(
                    order['_id'].toString(),
                    item['_id'].toString(),
                  ).then((res) {
                    setState(() {
                      final updatedOrder = (res is Map && res['order'] != null) ? res['order'] : res;
                      final idx = _orders.indexWhere(
                        (o) => o is Map && o['_id'].toString() == order['_id'].toString(),
                      );
                      if (idx != -1) {
                        if (res is Map && res['cancelled'] == true) {
                          _orders.removeAt(idx);
                        } else {
                          _orders[idx] = {
                            ..._orders[idx] as Map,
                            'items': updatedOrder['items'],
                            'estimatedTotal': updatedOrder['estimatedTotal'],
                            'subTotal': updatedOrder['subTotal'],
                          };
                        }
                      }
                    });
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Item removed')),
                      );
                    }
                  }).catchError((err) {
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Failed: $err')),
                      );
                    }
                  });
                },
                borderRadius: BorderRadius.circular(10.r),
                child: Container(
                  width: 16.r,
                  height: 16.r,
                  decoration: BoxDecoration(
                    color: Colors.red.shade50,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    LucideIcons.x,
                    size: 9.sp,
                    color: Colors.red.shade400,
                  ),
                ),
              ),
            ],
          ],
        ),
        if (note.isNotEmpty) ...[
          Padding(
            padding: EdgeInsets.only(top: 4.h, left: 24.w),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 3.h),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(8.r),
                border: Border.all(color: const Color(0xFFFED7AA)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('📝', style: TextStyle(fontSize: 10.sp)),
                  SizedBox(width: 4.w),
                  Flexible(
                    child: Text(
                      note,
                      style: TextStyle(
                        fontSize: 10.sp,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFFC2410C),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildFoodTruckOrderCard(BuildContext context, dynamic order) {
    final status = (order['status']?.toString() ?? 'NEW').toUpperCase();
    final isPaid = order['paymentStatus'] == 'PAID';
    final isPayLaterOrder = order['paymentStatus'] == 'PAY_LATER';
    final isServed = status == 'SERVED' && !isPayLaterOrder;

    double total = 0;
    final items = order['items'] ?? [];
    if (items is List) {
      for (var i in items) {
        if (i is! Map) continue;
        final itemData = i['item'];
        final price = num.tryParse(
              ((itemData is Map ? itemData['branchPrice'] : null) ?? i['basePrice'] ?? 0).toString(),
            ) ??
            0;
        final qty = num.tryParse((i['quantity'] ?? 1).toString()) ?? 1;
        total += (price * qty);
      }
    }

    final orderId = order['_id']?.toString() ?? '';
    final last4 = orderId.length >= 4
        ? orderId.substring(orderId.length - 4).toUpperCase()
        : orderId.toUpperCase();
    final truckBill = _pickupBill(order);

    final Color stripeColor = status == 'NEW'
        ? const Color(0xFF60A5FA)
        : status == 'ACCEPTED'
            ? const Color(0xFF818CF8)
            : status == 'PREPARING'
                ? const Color(0xFFFB923C)
                : status == 'READY'
                    ? const Color(0xFFC084FC)
                    : const Color(0xFF4ADE80);

    return Opacity(
      opacity: isServed && isPaid ? 0.65 : 1.0,
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20.r),
          border: Border.all(
            color: isPayLaterOrder
                ? Colors.amber.shade200
                : isServed
                    ? const Color(0xFFDCFCE7)
                    : const Color(0xFFE2E8F0),
            width: 1.r,
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withAlpha(8),
              blurRadius: 10.r,
              offset: Offset(0, 4.h),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // ── Top stripe ──
            Container(height: 4.h, width: double.infinity, color: stripeColor),

            // ── Header ──
            Padding(
              padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          _buildStatusBadge(status),
                          if (isPayLaterOrder) ...[
                            SizedBox(width: 6.w),
                            Container(
                              padding: EdgeInsets.symmetric(horizontal: 6.w, vertical: 2.h),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFFBEB),
                                borderRadius: BorderRadius.circular(12.r),
                                border: Border.all(color: const Color(0xFFFDE68A)),
                              ),
                              child: Text(
                                'PAY LATER',
                                style: TextStyle(
                                  fontSize: 8.sp,
                                  fontWeight: FontWeight.w900,
                                  color: const Color(0xFFD97706),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      Row(
                        children: [
                          // Order ID badge
                          Container(
                            padding: EdgeInsets.symmetric(horizontal: 6.w, vertical: 2.h),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0F172A),
                              borderRadius: BorderRadius.circular(8.r),
                            ),
                            child: Text(
                              '#$last4',
                              style: TextStyle(
                                fontSize: 8.sp,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                letterSpacing: 1.w,
                              ),
                            ),
                          ),
                          SizedBox(width: 4.w),
                          InkWell(
                            onTap: () => setState(() => _viewDetails = order),
                            borderRadius: BorderRadius.circular(8.r),
                            child: Padding(
                              padding: EdgeInsets.all(4.r),
                              child: Icon(
                                LucideIcons.user,
                                size: 15.sp,
                                color: const Color(0xFF94A3B8),
                              ),
                            ),
                          ),
                          if (_canDeleteOrders) ...[ // Operations-only managers cannot delete orders
                          SizedBox(width: 4.w),
                          InkWell(
                            onTap: () => _cancelOrder(orderId),
                            borderRadius: BorderRadius.circular(8.r),
                            child: Padding(
                              padding: EdgeInsets.all(4.r),
                              child: Icon(
                                LucideIcons.trash2,
                                size: 15.sp,
                                color: const Color(0xFF94A3B8),
                              ),
                            ),
                          ),
                          ],
                        ],
                      ),
                    ],
                  ),
                  SizedBox(height: 8.h),
                  Text(
                    orTextFallback(order['customerName'], 'Guest').toUpperCase(),
                    style: TextStyle(
                      fontSize: 16.sp,
                      fontWeight: FontWeight.w900,
                      color: const Color(0xFF0F172A),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  SizedBox(height: 4.h),
                  Row(
                    children: [
                      Icon(LucideIcons.clock, size: 11.sp, color: const Color(0xFF94A3B8)),
                      SizedBox(width: 4.w),
                      Text(
                        _formatTime(order['createdAt']),
                        style: TextStyle(
                          fontSize: 10.sp,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF94A3B8),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // ── Items List ──
            Container(
              padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 10.h),
              decoration: const BoxDecoration(
                color: Color(0xFFF8FAFC),
                border: Border.symmetric(
                  horizontal: BorderSide(color: Color(0xFFF1F5F9)),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: 150.h),
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (items is List)
                            for (int iIdx = 0; iIdx < items.length; iIdx++) ...[
                              _buildFoodTruckItemRow(order, items[iIdx]),
                              if (iIdx < items.length - 1) SizedBox(height: 6.h),
                            ],
                        ],
                      ),
                    ),
                  ),
                  // Add Items button (hidden when served/paid)
                  if (!_viewOnly && !isServed && !isPaid) ...[
                    SizedBox(height: 8.h),
                    CustomPaint(
                      painter: DashedRectPainter(
                        color: const Color(0xFFCBD5E1),
                        strokeWidth: 1.r,
                        gap: 4.w,
                        borderRadius: 12.r,
                      ),
                      child: InkWell(
                        onTap: () {
                          setState(() {
                            _appendTarget = {
                              'currentOrderId': order['_id'],
                              'customerName': orTextFallback(order['customerName'], 'Guest'),
                            };
                          });
                          _openMenuModal();
                        },
                        borderRadius: BorderRadius.circular(12.r),
                        child: Container(
                          width: double.infinity,
                          padding: EdgeInsets.symmetric(vertical: 8.h),
                          alignment: Alignment.center,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(LucideIcons.plus, size: 12.sp, color: const Color(0xFF94A3B8)),
                              SizedBox(width: 4.w),
                              Text(
                                '+ ADD ITEMS',
                                style: TextStyle(
                                  fontSize: 9.sp,
                                  fontWeight: FontWeight.w900,
                                  color: const Color(0xFF94A3B8),
                                  letterSpacing: 1.w,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),

            // ── Footer ──
            Padding(
              padding: EdgeInsets.all(14.r),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'TOTAL',
                        style: TextStyle(
                          fontSize: 9.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFF94A3B8),
                          letterSpacing: 2.w,
                        ),
                      ),
                      Text(
                        '₹${total.toInt()}',
                        style: TextStyle(
                          fontSize: 20.sp,
                          fontWeight: FontWeight.w900,
                          color: const Color(0xFF0F172A),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 10.h),

                  // ── Already Paid badge + Checkout (food truck: shown in live orders when paid but not yet served) ──
                  if (isPaid && !isServed) ...[
                    Container(
                      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0FDF4),
                        borderRadius: BorderRadius.circular(12.r),
                        border: Border.all(color: const Color(0xFFDCFCE7)),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '✓ PAID',
                                style: TextStyle(
                                  fontSize: 10.sp,
                                  fontWeight: FontWeight.w900,
                                  color: const Color(0xFF16A34A),
                                  letterSpacing: 1.w,
                                ),
                              ),
                              if (order['paymentMethod'] != null &&
                                  order['paymentMethod'].toString().isNotEmpty)
                                Text(
                                  'via ${order['paymentMethod']}',
                                  style: TextStyle(
                                    fontSize: 8.5.sp,
                                    fontWeight: FontWeight.bold,
                                    color: const Color(0xFF4ADE80),
                                  ),
                                ),
                            ],
                          ),
                          ElevatedButton(
                            onPressed: _statusUpdating == order['_id']
                                ? null
                                : () => _updateStatus(order, 'SERVED'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF16A34A),
                              foregroundColor: Colors.white,
                              padding: EdgeInsets.symmetric(
                                horizontal: 14.w,
                                vertical: 8.h,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10.r),
                              ),
                              elevation: 0,
                            ),
                            child: Text(
                              _statusUpdating == order['_id'] ? '...' : 'CHECKOUT',
                              style: TextStyle(
                                fontSize: 9.sp,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.5.w,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: 8.h),
                  ],

                  // ── Served & Fully Done ──
                  if (isServed && isPaid) ...[
                    Container(
                      width: double.infinity,
                      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0FDF4),
                        borderRadius: BorderRadius.circular(12.r),
                        border: Border.all(color: const Color(0xFFDCFCE7)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '✓ SERVED & PAID',
                                  style: TextStyle(
                                    fontSize: 10.sp,
                                    fontWeight: FontWeight.w900,
                                    color: const Color(0xFF16A34A),
                                    letterSpacing: 1.w,
                                  ),
                                ),
                                if (order['paymentMethod'] != null &&
                                    order['paymentMethod'].toString().isNotEmpty)
                                  Text(
                                    'via ${order['paymentMethod']}',
                                    style: TextStyle(
                                      fontSize: 8.5.sp,
                                      fontWeight: FontWeight.bold,
                                      color: const Color(0xFF4ADE80),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (_canEditServed(order)) ...[
                            _editServedButton(order, 13.sp),
                            SizedBox(width: 8.w),
                          ],
                          IconButton(
                            icon: Icon(
                              LucideIcons.printer,
                              size: 16.sp,
                              color: const Color(0xFF16A34A),
                            ),
                            onPressed: () => _printOrderBill(order),
                            tooltip: 'Reprint Bill',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // ── Pay Later: Collect Payment buttons ──
                  if (isPayLaterOrder) ...[
                    Text(
                      'COLLECT PAYMENT',
                      style: TextStyle(
                        fontSize: 8.sp,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFFD97706),
                        letterSpacing: 1.w,
                      ),
                    ),
                    SizedBox(height: 6.h),
                    Row(
                      children: [
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () => _clearPayLaterPayment(order, 'CASH'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.amber.shade50,
                              foregroundColor: Colors.amber.shade700,
                              padding: EdgeInsets.symmetric(vertical: 10.h),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10.r),
                                side: BorderSide(color: Colors.amber.shade200),
                              ),
                              elevation: 0,
                            ),
                            child: Text(
                              _paymentUpdating == '${order['_id']}-CASH' ? '...' : 'CASH',
                              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 9.sp),
                            ),
                          ),
                        ),
                        SizedBox(width: 6.w),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () => _clearPayLaterPayment(order, 'UPI'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.amber.shade50,
                              foregroundColor: Colors.amber.shade700,
                              padding: EdgeInsets.symmetric(vertical: 10.h),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10.r),
                                side: BorderSide(color: Colors.amber.shade200),
                              ),
                              elevation: 0,
                            ),
                            child: Text(
                              _paymentUpdating == '${order['_id']}-UPI' ? '...' : 'UPI',
                              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 9.sp),
                            ),
                          ),
                        ),
                        SizedBox(width: 6.w),
                        Expanded(
                          child: ElevatedButton(
                            onPressed: () => _clearPayLaterPayment(order, 'CARD'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.amber.shade50,
                              foregroundColor: Colors.amber.shade700,
                              padding: EdgeInsets.symmetric(vertical: 10.h),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10.r),
                                side: BorderSide(color: Colors.amber.shade200),
                              ),
                              elevation: 0,
                            ),
                            child: Text(
                              _paymentUpdating == '${order['_id']}-CARD' ? '...' : 'CARD',
                              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 9.sp),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],

                  // ── Collect Payment (active, unpaid orders) ──
                  if (!isPaid && !isServed && !isPayLaterOrder) ...[
                    if (truckBill.discountAmount > 0) ...[
                      _buildPayableRow(truckBill, large: true),
                      SizedBox(height: 8.h),
                    ],
                    Text(
                      'COLLECT PAYMENT',
                      style: TextStyle(
                        fontSize: 8.sp,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFFF97316),
                        letterSpacing: 1.w,
                      ),
                    ),
                    SizedBox(height: 6.h),
                    Row(
                      children: ['CASH', 'UPI', 'CARD'].map((method) {
                        final isLoading = _paymentUpdating == '${order['_id']}-$method';
                        return Expanded(
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: 2.w),
                            child: OutlinedButton(
                              onPressed: _paymentUpdating != null
                                  ? null
                                  : () => _handleCollectEarly(order, method),
                              style: OutlinedButton.styleFrom(
                                backgroundColor: const Color(0xFFF8FAFC),
                                foregroundColor: const Color(0xFF334155),
                                side: const BorderSide(color: Color(0xFFE2E8F0)),
                                padding: EdgeInsets.symmetric(vertical: 10.h),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10.r),
                                ),
                              ),
                              child: isLoading
                                  ? SizedBox(
                                      width: 12.r,
                                      height: 12.r,
                                      child: const CircularProgressIndicator(
                                        strokeWidth: 2,
                                        valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF334155)),
                                      ),
                                    )
                                  : Text(
                                      method,
                                      style: TextStyle(
                                        fontSize: 9.sp,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: 0.5.w,
                                      ),
                                    ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    SizedBox(height: 6.h),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: () => setState(() => _splitTarget = order),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: const Color(0xFFFAF5FF),
                          foregroundColor: const Color(0xFF9333EA),
                          side: const BorderSide(color: Color(0xFFE9D5FF)),
                          padding: EdgeInsets.symmetric(vertical: 10.h),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10.r),
                          ),
                        ),
                        child: Text(
                          '✂  SPLIT',
                          style: TextStyle(
                            fontSize: 9.sp,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: 6.h),
                    _buildDiscountButton(order, truckBill),
                    SizedBox(height: 6.h),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _payLaterUpdating == order['_id']
                                ? null
                                : () => _initiatePayLater(order),
                            style: OutlinedButton.styleFrom(
                              backgroundColor: const Color(0xFFFFFBEB),
                              foregroundColor: const Color(0xFFD97706),
                              side: const BorderSide(color: Color(0xFFFDE68A)),
                              padding: EdgeInsets.symmetric(vertical: 10.h),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10.r),
                              ),
                            ),
                            child: Text(
                              _payLaterUpdating == order['_id'] ? '...' : 'PAY LATER',
                              style: TextStyle(
                                fontSize: 9.sp,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                        if (_canDeleteOrders) ...[ // Operations-only managers cannot delete orders
                        SizedBox(width: 8.w),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _cancelOrder(orderId),
                            style: OutlinedButton.styleFrom(
                              backgroundColor: const Color(0xFFFFF1F2),
                              foregroundColor: const Color(0xFFEF4444),
                              side: const BorderSide(color: Color(0xFFFECACA)),
                              padding: EdgeInsets.symmetric(vertical: 10.h),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10.r),
                              ),
                            ),
                            child: Text(
                              'CANCEL',
                              style: TextStyle(
                                fontSize: 9.sp,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // MODALS
  // ─────────────────────────────────────────────────────────────

  Widget _buildShiftModal() {
    return Container(
      color: const Color(0xFF0F172A).withAlpha(150),
      alignment: Alignment.center,
      padding: EdgeInsets.all(24.r),
      child: Material(
        color: Colors.transparent,
        child: Container(
          constraints: BoxConstraints(maxWidth: 400.w),
          padding: EdgeInsets.all(40.r),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(48.r),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'SHIFT TABLE',
                style: TextStyle(
                  fontSize: 24.sp,
                  fontWeight: FontWeight.w900,
                  color: const Color(0xFF0F172A),
                ),
              ),
              SizedBox(height: 8.h),
              Text(
                'FROM TABLE ${_shiftingOrder['tableNumber']}',
                style: TextStyle(
                  fontSize: 10.sp,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey,
                  letterSpacing: 2.w,
                ),
              ),
              SizedBox(height: 32.h),
              TextField(
                autofocus: true,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 32.sp, fontWeight: FontWeight.w900),
                onChanged: (val) => setState(() => _newTableValue = val),
                decoration: InputDecoration(
                  hintText: '00',
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24.r),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
              SizedBox(height: 32.h),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: () => setState(() => _shiftingOrder = null),
                      child: const Text(
                        'CANCEL',
                        style: TextStyle(
                          color: Colors.grey,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _confirmTableShift,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0F172A),
                        foregroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 20.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16.r),
                        ),
                      ),
                      child: const Text(
                        'CONFIRM',
                        style: TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetailsModal() {
    return Container(
      color: const Color(0xFF0F172A).withAlpha(150),
      alignment: Alignment.center,
      padding: EdgeInsets.all(24.r),
      child: Material(
        color: Colors.transparent,
        child: Container(
          constraints: BoxConstraints(maxWidth: 400.w),
          padding: EdgeInsets.all(40.r),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(48.r),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'CUSTOMER INFO',
                    style: TextStyle(
                      fontSize: 20.sp,
                      fontWeight: FontWeight.w900,
                      color: const Color(0xFF0F172A),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      LucideIcons.xCircle,
                      color: Colors.grey,
                      size: 24.sp,
                    ),
                    onPressed: () => setState(() => _viewDetails = null),
                  ),
                ],
              ),
              SizedBox(height: 32.h),
              Container(
                padding: EdgeInsets.all(24.r),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(32.r),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: EdgeInsets.all(16.r),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16.r),
                      ),
                      child: Icon(
                        LucideIcons.user,
                        color: Colors.orange,
                        size: 24.sp,
                      ),
                    ),
                    SizedBox(width: 20.w),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'NAME',
                          style: TextStyle(
                            fontSize: 10.sp,
                            fontWeight: FontWeight.w900,
                            color: Colors.grey,
                            letterSpacing: 2.w,
                          ),
                        ),
                        SizedBox(height: 4.h),
                        Text(
                          orTextFallback(_viewDetails['customerName'], 'Walk-in Guest'),
                          style: TextStyle(
                            fontSize: 16.sp,
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF0F172A),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              SizedBox(height: 24.h),
              Container(
                padding: EdgeInsets.all(24.r),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(32.r),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: EdgeInsets.all(16.r),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16.r),
                      ),
                      child: Icon(
                        LucideIcons.phone,
                        color: Colors.orange,
                        size: 24.sp,
                      ),
                    ),
                    SizedBox(width: 20.w),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'CONTACT',
                          style: TextStyle(
                            fontSize: 10.sp,
                            fontWeight: FontWeight.w900,
                            color: Colors.grey,
                            letterSpacing: 2.w,
                          ),
                        ),
                        SizedBox(height: 4.h),
                        Text(
                          // Older table orders stored "NA" as the phone.
                          _viewDetails['customerPhone']?.toString().trim() == 'NA'
                              ? 'Not Provided'
                              : orTextFallback(_viewDetails['customerPhone'], 'Not Provided'),
                          style: TextStyle(
                            fontSize: 16.sp,
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF0F172A),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              SizedBox(height: 32.h),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: () => setState(() => _viewDetails = null),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF0F172A),
                    foregroundColor: Colors.white,
                    padding: EdgeInsets.symmetric(vertical: 20.h),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16.r),
                    ),
                  ),
                  child: const Text(
                    'CLOSE',
                    style: TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPaymentModal() {
    return Container(
      color: const Color(0xFF0F172A).withAlpha(150),
      alignment: Alignment.center,
      padding: EdgeInsets.all(24.r),
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 400.w,
          padding: EdgeInsets.all(40.r),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(48.r),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'COLLECT PAYMENT',
                style: TextStyle(
                  fontSize: 24.sp,
                  fontWeight: FontWeight.w900,
                  color: const Color(0xFF0F172A),
                ),
              ),
              SizedBox(height: 8.h),
              Text(
                'SETTLE BILL BEFORE SERVING',
                style: TextStyle(
                  fontSize: 10.sp,
                  fontWeight: FontWeight.bold,
                  color: Colors.grey,
                  letterSpacing: 2.w,
                ),
              ),
              SizedBox(height: 32.h),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => _collectPayment('CASH'),
                      icon: Icon(LucideIcons.banknote, size: 20.sp),
                      label: const Text('CASH'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                        foregroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 24.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24.r),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: 16.w),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: () => _collectPayment('UPI'),
                      icon: Icon(LucideIcons.smartphone, size: 20.sp),
                      label: const Text('UPI'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blue,
                        foregroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 24.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24.r),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 24.h),
              TextButton(
                onPressed: () => setState(() {
                  _paymentOrder = null;
                  _paymentModal = false;
                }),
                child: const Text(
                  'CANCEL',
                  style: TextStyle(
                    color: Colors.grey,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPayLaterModal() {
    return PayLaterModalWidget(
      order: _payLaterTarget['order'],
      defaultName: _payLaterTarget['defaultName'],
      // Payable after GST and discount, which the backend will save
      orderTotal: _pickupBill(_payLaterTarget['order']).finalAmount,
      onConfirm: (name, paidNow, remaining) {
        _handlePayLater(_payLaterTarget['order'], name, paidNow, remaining);
      },
      onCancel: () => setState(() => _payLaterTarget = null),
    );
  }

  Widget _buildDiscountModal() {
    final order = _orders.firstWhere(
      (o) => o is Map && o['_id']?.toString() == _discountTargetId,
      orElse: () => null,
    );
    if (order == null) return const SizedBox.shrink(); // order left the live list
    final orderId = _discountTargetId!;
    return DiscountModalWidget(
      key: ValueKey(orderId),
      initial: _pickupDiscounts[orderId] ?? LocalDiscount.none,
      billFor: (discount) => _pickupBill(order, discount),
      onApply: (discount) {
        _setPickupDiscount(orderId, discount);
        setState(() => _discountTargetId = null);
      },
      onRemove: () {
        _setPickupDiscount(orderId, LocalDiscount.none);
        setState(() => _discountTargetId = null);
      },
    );
  }

  Widget _buildSplitPaymentModal() {
    return SplitPaymentModalWidget(
      order: _splitTarget,
      isLoading: _splitLoading,
      onConfirm: (payments) {
        _handleSplitPayment(_splitTarget, payments);
      },
      onCancel: () => setState(() => _splitTarget = null),
    );
  }
}

/// Website discount modal: % or ₹ off a pickup / food-truck bill (after GST).
/// Edits a draft; Apply is disabled while the draft is invalid, Remove clears
/// the discount. Tapping outside does nothing, as on the website.
class DiscountModalWidget extends StatefulWidget {
  final LocalDiscount initial;
  final PickupBill Function(LocalDiscount) billFor;
  final ValueChanged<LocalDiscount> onApply;
  final VoidCallback onRemove;

  const DiscountModalWidget({
    super.key,
    required this.initial,
    required this.billFor,
    required this.onApply,
    required this.onRemove,
  });

  @override
  State<DiscountModalWidget> createState() => _DiscountModalWidgetState();
}

class _DiscountModalWidgetState extends State<DiscountModalWidget> {
  late LocalDiscount _draft = widget.initial;
  late final TextEditingController _valueCtrl = TextEditingController(text: widget.initial.value);

  static const _orange = Color(0xFFF97316);

  @override
  void dispose() {
    _valueCtrl.dispose();
    super.dispose();
  }

  void _setType(String type) => setState(() {
        _draft = LocalDiscount(type: type);
        _valueCtrl.clear();
      });

  void _setValue(String value) =>
      setState(() => _draft = LocalDiscount(type: _draft.type, value: value));

  Widget _typeButton(String type, String label) {
    final selected = _draft.type == type;
    return Expanded(
      child: InkWell(
        onTap: () => _setType(type),
        borderRadius: BorderRadius.circular(16.r),
        child: Container(
          padding: EdgeInsets.symmetric(vertical: 12.h),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? _orange : const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(16.r),
            border: Border.all(color: selected ? _orange : const Color(0xFFE2E8F0), width: 2),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.sp,
              fontWeight: FontWeight.w900,
              color: selected ? Colors.white : const Color(0xFF94A3B8),
            ),
          ),
        ),
      ),
    );
  }

  Widget _previewRow(String label, String value, Color color, {double size = 13}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: color)),
        Text(value, style: TextStyle(fontSize: size.sp, fontWeight: FontWeight.w900, color: color)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bill = widget.billFor(_draft);
    final isPct = _draft.type == discountPercentage;

    return Container(
      color: const Color(0xFF0F172A).withAlpha(150),
      alignment: Alignment.center,
      padding: EdgeInsets.all(24.r),
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 400.w,
          padding: EdgeInsets.all(32.r),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(48.r),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40.r,
                      height: 40.r,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFF7ED),
                        borderRadius: BorderRadius.circular(16.r),
                      ),
                      child: Icon(Icons.currency_rupee, color: _orange, size: 20.sp),
                    ),
                    SizedBox(width: 12.w),
                    Text(
                      'DISCOUNT',
                      style: TextStyle(
                        fontSize: 20.sp,
                        fontWeight: FontWeight.w900,
                        color: const Color(0xFF0F172A),
                      ),
                    ),
                  ],
                ),
                SizedBox(height: 8.h),
                Text(
                  'BILL: ₹${inr(bill.total)}${bill.gstRate > 0 ? ' (INCL. GST ${inr(bill.gstRate)}%)' : ''}',
                  style: TextStyle(
                    fontSize: 10.sp,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey,
                    letterSpacing: 1.w,
                  ),
                ),
                SizedBox(height: 24.h),
                Row(
                  children: [
                    _typeButton(discountPercentage, '% OFF'),
                    SizedBox(width: 8.w),
                    _typeButton(discountFixed, '₹ OFF'),
                  ],
                ),
                if (isPct) ...[
                  SizedBox(height: 12.h),
                  Row(
                    children: [
                      for (final p in const [5, 10, 15, 20]) ...[
                        if (p != 5) SizedBox(width: 8.w),
                        Expanded(
                          child: InkWell(
                            onTap: () {
                              _valueCtrl.text = '$p';
                              _setValue('$p');
                            },
                            borderRadius: BorderRadius.circular(12.r),
                            child: Container(
                              padding: EdgeInsets.symmetric(vertical: 8.h),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: _draft.numeric == p ? const Color(0xFFFFEDD5) : Colors.white,
                                borderRadius: BorderRadius.circular(12.r),
                                border: Border.all(
                                  color: _draft.numeric == p ? const Color(0xFFFDBA74) : const Color(0xFFE2E8F0),
                                ),
                              ),
                              child: Text(
                                '$p%',
                                style: TextStyle(
                                  fontSize: 10.sp,
                                  fontWeight: FontWeight.w900,
                                  color: _draft.numeric == p ? const Color(0xFFEA580C) : const Color(0xFF94A3B8),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
                if (_draft.type != discountNone) ...[
                  SizedBox(height: 12.h),
                  TextField(
                    controller: _valueCtrl,
                    autofocus: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    // Website: no negatives
                    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d*'))],
                    textAlign: TextAlign.center,
                    onChanged: _setValue,
                    decoration: InputDecoration(
                      prefixIcon: Padding(
                        padding: EdgeInsets.only(left: 16.w, right: 8.w),
                        child: Text(
                          isPct ? '%' : '₹',
                          style: TextStyle(
                            fontSize: 20.sp,
                            fontWeight: FontWeight.w900,
                            color: Colors.grey,
                          ),
                        ),
                      ),
                      prefixIconConstraints: const BoxConstraints(minWidth: 0, minHeight: 0),
                      hintText: isPct ? 'Discount %' : 'Discount ₹',
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24.r),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: EdgeInsets.all(20.r),
                    ),
                    style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w900),
                  ),
                ],
                if (bill.error != null) ...[
                  SizedBox(height: 8.h),
                  Text(
                    bill.error!,
                    style: TextStyle(
                      fontSize: 11.sp,
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFFEF4444),
                    ),
                  ),
                ],
                SizedBox(height: 16.h),
                Container(
                  padding: EdgeInsets.all(16.r),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(16.r),
                    border: Border.all(color: const Color(0xFFF1F5F9)),
                  ),
                  child: Column(
                    children: [
                      _previewRow('BILL', '₹${inr(bill.total)}', const Color(0xFF334155)),
                      SizedBox(height: 8.h),
                      _previewRow('DISCOUNT', '- ₹${inr(bill.discountAmount)}', const Color(0xFFEF4444)),
                      Divider(height: 24.h),
                      _previewRow('PAYABLE', '₹${inr(bill.finalAmount)}', const Color(0xFF059669), size: 16),
                    ],
                  ),
                ),
                SizedBox(height: 24.h),
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        onPressed: widget.onRemove,
                        child: Text(
                          'REMOVE',
                          style: TextStyle(
                            color: Colors.grey,
                            fontWeight: FontWeight.w900,
                            fontSize: 11.sp,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ElevatedButton(
                        onPressed: bill.error != null ? null : () => widget.onApply(_draft),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _orange,
                          foregroundColor: Colors.white,
                          padding: EdgeInsets.symmetric(vertical: 20.h),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16.r),
                          ),
                        ),
                        child: Text(
                          'APPLY',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 11.sp,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PayLaterModalWidget extends StatefulWidget {
  final dynamic order;
  final String defaultName;
  // Payable after GST and discount; the item sum when not given.
  final num? orderTotal;
  final Function(String, num, num?) onConfirm;
  final VoidCallback onCancel;

  const PayLaterModalWidget({
    super.key,
    required this.order,
    required this.defaultName,
    this.orderTotal,
    required this.onConfirm,
    required this.onCancel,
  });

  @override
  State<PayLaterModalWidget> createState() => _PayLaterModalWidgetState();
}

class _PayLaterModalWidgetState extends State<PayLaterModalWidget> {
  late TextEditingController _nameCtrl;
  late TextEditingController _paidCtrl;
  bool _partialMode = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.defaultName);
    _paidCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _paidCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final num orderTotal = widget.orderTotal ?? orderItemsSum(widget.order);

    final paidNowVal = num.tryParse(_paidCtrl.text) ?? 0;
    final remaining = (orderTotal > 0 && paidNowVal > 0)
        ? fix2(orderTotal - paidNowVal)
        : null;

    final isConfirmDisabled =
        _nameCtrl.text.trim().isEmpty ||
        (_partialMode && paidNowVal > 0 && paidNowVal >= orderTotal);

    return Container(
      color: const Color(0xFF0F172A).withAlpha(150),
      alignment: Alignment.center,
      padding: EdgeInsets.all(24.r),
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 400.w,
          padding: EdgeInsets.all(32.r),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(48.r),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    LucideIcons.alertCircle,
                    color: Colors.orange,
                    size: 28.sp,
                  ),
                  SizedBox(width: 12.w),
                  Text(
                    'PAY LATER',
                    style: TextStyle(
                      fontSize: 20.sp,
                      fontWeight: FontWeight.w900,
                      color: const Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 8.h),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Enter customer name to track this order',
                  style: TextStyle(
                    fontSize: 10.sp,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey,
                    letterSpacing: 1.w,
                  ),
                ),
              ),
              SizedBox(height: 24.h),
              // Past customers of this branch (same suggest API as Create Order)
              CustomerSuggestField(
                controller: _nameCtrl,
                autofocus: true,
                onChanged: (v) => setState(() {}),
                onSelected: (c) => setState(() {
                  _nameCtrl.value = TextEditingValue(
                    text: c.name,
                    selection: TextSelection.collapsed(offset: c.name.length),
                  );
                }),
                decoration: InputDecoration(
                  hintText: 'Customer name...',
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24.r),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: EdgeInsets.all(20.r),
                ),
                style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w900),
              ),
              SizedBox(height: 16.h),
              if (orderTotal > 0)
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () {
                      setState(() {
                        _partialMode = !_partialMode;
                        _paidCtrl.clear();
                      });
                    },
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _partialMode
                          ? Colors.orange.shade50
                          : Colors.grey.shade50,
                      foregroundColor: _partialMode
                          ? Colors.orange
                          : Colors.grey,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16.r),
                      ),
                      padding: EdgeInsets.symmetric(vertical: 16.h),
                    ),
                    child: Text(
                      _partialMode
                          ? 'Partial payment ON'
                          : 'Paid something now? (optional)',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 11.sp,
                      ),
                    ),
                  ),
                ),
              if (_partialMode) ...[
                SizedBox(height: 16.h),
                TextField(
                  controller: _paidCtrl,
                  keyboardType: TextInputType.number,
                  onChanged: (v) => setState(() {}),
                  decoration: InputDecoration(
                    prefixIcon: const Icon(
                      Icons.currency_rupee,
                      color: Colors.grey,
                    ),
                    hintText: 'Amount paid now...',
                    filled: true,
                    fillColor: Colors.grey.shade50,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24.r),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: EdgeInsets.all(20.r),
                  ),
                  style: TextStyle(
                    fontSize: 18.sp,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                if (paidNowVal > 0) ...[
                  SizedBox(height: 16.h),
                  Container(
                    padding: EdgeInsets.all(16.r),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(16.r),
                    ),
                    child: Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'TOTAL BILL',
                              style: TextStyle(
                                fontSize: 10.sp,
                                fontWeight: FontWeight.w900,
                                color: Colors.grey,
                              ),
                            ),
                            Text(
                              '₹${inr(orderTotal)}',
                              style: TextStyle(
                                fontSize: 14.sp,
                                fontWeight: FontWeight.w900,
                                color: Colors.black87,
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 8.h),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'PAID NOW',
                              style: TextStyle(
                                fontSize: 10.sp,
                                fontWeight: FontWeight.w900,
                                color: Colors.green,
                              ),
                            ),
                            Text(
                              '- ₹${inr(paidNowVal)}',
                              style: TextStyle(
                                fontSize: 14.sp,
                                fontWeight: FontWeight.w900,
                                color: Colors.green,
                              ),
                            ),
                          ],
                        ),
                        Divider(height: 24.h),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'REMAINING',
                              style: TextStyle(
                                fontSize: 10.sp,
                                fontWeight: FontWeight.w900,
                                color: Colors.orange,
                              ),
                            ),
                            Text(
                              '₹${inr(remaining ?? 0)}',
                              style: TextStyle(
                                fontSize: 16.sp,
                                fontWeight: FontWeight.w900,
                                color: Colors.orange,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ],
              SizedBox(height: 24.h),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: widget.onCancel,
                      child: Text(
                        'CANCEL',
                        style: TextStyle(
                          color: Colors.grey,
                          fontWeight: FontWeight.w900,
                          fontSize: 11.sp,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: isConfirmDisabled
                          ? null
                          : () {
                              widget.onConfirm(
                                _nameCtrl.text.trim(),
                                _partialMode ? paidNowVal : 0,
                                _partialMode && paidNowVal > 0
                                    ? remaining
                                    : orderTotal,
                              );
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.orange,
                        foregroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 20.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16.r),
                        ),
                      ),
                      child: Text(
                        'CONFIRM',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 11.sp,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class SplitPaymentModalWidget extends StatefulWidget {
  final dynamic order;
  final bool isLoading;
  final Function(List<Map<String, dynamic>>) onConfirm;
  final VoidCallback onCancel;

  const SplitPaymentModalWidget({
    super.key,
    required this.order,
    required this.isLoading,
    required this.onConfirm,
    required this.onCancel,
  });

  @override
  State<SplitPaymentModalWidget> createState() =>
      _SplitPaymentModalWidgetState();
}

class _SplitPaymentModalWidgetState extends State<SplitPaymentModalWidget> {
  String _method1 = "CASH";
  String _method2 = "UPI";
  final TextEditingController _amt1Ctrl = TextEditingController();

  final List<String> methods = ["CASH", "UPI", "CARD"];

  @override
  void dispose() {
    _amt1Ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    num orderTotal = 0;
    if (widget.order['items'] is List) {
      for (var i in widget.order['items']) {
        final price =
            num.tryParse(
              ((i['item'] is Map ? i['item']['branchPrice'] : null) ??
                      i['basePrice'] ??
                      0)
                  .toString(),
            ) ??
            0;
        final qty = num.tryParse((i['quantity'] ?? 1).toString()) ?? 1;
        orderTotal += (price * qty);
      }
    }

    final amt1 = num.tryParse(_amt1Ctrl.text) ?? 0;
    final amt2 = _amt1Ctrl.text.isNotEmpty
        ? (orderTotal - amt1 > 0 ? orderTotal - amt1 : 0)
        : 0;

    final isValid = _method1 != _method2 && amt1 > 0 && amt1 < orderTotal;

    return Container(
      color: const Color(0xFF0F172A).withAlpha(150),
      alignment: Alignment.center,
      padding: EdgeInsets.all(24.r),
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 400.w,
          // phones: a bit less padding; scrolls when the keyboard leaves little room
          padding: EdgeInsets.all(MediaQuery.sizeOf(context).width < 600 ? 24.r : 32.r),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(48.r),
          ),
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.currency_rupee, color: Colors.purple, size: 28.sp),
                  SizedBox(width: 12.w),
                  Text(
                    'SPLIT PAYMENT',
                    style: TextStyle(
                      fontSize: 20.sp,
                      fontWeight: FontWeight.w900,
                      color: const Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
              SizedBox(height: 8.h),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Total: ₹$orderTotal',
                  style: TextStyle(
                    fontSize: 11.sp,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey,
                    letterSpacing: 1.w,
                  ),
                ),
              ),
              SizedBox(height: 24.h),

              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'FIRST PAYMENT METHOD',
                  style: TextStyle(
                    fontSize: 10.sp,
                    fontWeight: FontWeight.w900,
                    color: Colors.grey,
                    letterSpacing: 1.w,
                  ),
                ),
              ),
              SizedBox(height: 8.h),
              Row(
                children: methods
                    .map(
                      (m) => Expanded(
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 4.w),
                          child: ElevatedButton(
                            onPressed: () {
                              setState(() {
                                _method1 = m;
                                if (m == _method2) {
                                  _method2 = methods.firstWhere(
                                    (x) => x != m && x != _method1,
                                    orElse: () =>
                                        methods.firstWhere((x) => x != m),
                                  );
                                }
                              });
                            },
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _method1 == m
                                  ? Colors.purple.shade50
                                  : Colors.grey.shade50,
                              foregroundColor: _method1 == m
                                  ? Colors.purple
                                  : Colors.grey,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12.r),
                                side: BorderSide(
                                  color: _method1 == m
                                      ? Colors.purple.shade200
                                      : Colors.transparent,
                                ),
                              ),
                            ),
                            child: Text(
                              m,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 10.sp,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
              SizedBox(height: 16.h),
              TextField(
                controller: _amt1Ctrl,
                keyboardType: TextInputType.number,
                onChanged: (v) => setState(() {}),
                decoration: InputDecoration(
                  prefixIcon: const Icon(
                    Icons.currency_rupee,
                    color: Colors.grey,
                  ),
                  hintText: 'Amount paid by $_method1...',
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24.r),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: EdgeInsets.all(20.r),
                ),
                style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w900),
              ),
              SizedBox(height: 24.h),

              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'SECOND PAYMENT METHOD',
                  style: TextStyle(
                    fontSize: 10.sp,
                    fontWeight: FontWeight.w900,
                    color: Colors.grey,
                    letterSpacing: 1.w,
                  ),
                ),
              ),
              SizedBox(height: 8.h),
              Row(
                children: methods
                    .where((m) => m != _method1)
                    .map(
                      (m) => Expanded(
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 4.w),
                          child: ElevatedButton(
                            onPressed: () => setState(() => _method2 = m),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _method2 == m
                                  ? Colors.purple.shade50
                                  : Colors.grey.shade50,
                              foregroundColor: _method2 == m
                                  ? Colors.purple
                                  : Colors.grey,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12.r),
                                side: BorderSide(
                                  color: _method2 == m
                                      ? Colors.purple.shade200
                                      : Colors.transparent,
                                ),
                              ),
                            ),
                            child: Text(
                              m,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 10.sp,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
              SizedBox(height: 24.h),

              if (isValid)
                Container(
                  padding: EdgeInsets.all(16.r),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(16.r),
                  ),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _method1,
                            style: TextStyle(
                              fontSize: 10.sp,
                              fontWeight: FontWeight.w900,
                              color: Colors.grey,
                            ),
                          ),
                          Text(
                            '₹$amt1',
                            style: TextStyle(
                              fontSize: 14.sp,
                              fontWeight: FontWeight.w900,
                              color: Colors.black87,
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: 8.h),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            _method2,
                            style: TextStyle(
                              fontSize: 10.sp,
                              fontWeight: FontWeight.w900,
                              color: Colors.grey,
                            ),
                          ),
                          Text(
                            '₹$amt2',
                            style: TextStyle(
                              fontSize: 14.sp,
                              fontWeight: FontWeight.w900,
                              color: Colors.black87,
                            ),
                          ),
                        ],
                      ),
                      Divider(height: 24.h),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'TOTAL',
                            style: TextStyle(
                              fontSize: 10.sp,
                              fontWeight: FontWeight.w900,
                              color: Colors.green,
                            ),
                          ),
                          Text(
                            '₹$orderTotal ✓',
                            style: TextStyle(
                              fontSize: 14.sp,
                              fontWeight: FontWeight.w900,
                              color: Colors.green,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              SizedBox(height: 24.h),
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      onPressed: widget.onCancel,
                      child: Text(
                        'CANCEL',
                        style: TextStyle(
                          color: Colors.grey,
                          fontWeight: FontWeight.w900,
                          fontSize: 11.sp,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: (!isValid || widget.isLoading)
                          ? null
                          : () {
                              widget.onConfirm([
                                {'method': _method1, 'amount': amt1},
                                {'method': _method2, 'amount': amt2},
                              ]);
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.purple,
                        foregroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 20.h),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16.r),
                        ),
                      ),
                      child: Text(
                        widget.isLoading ? 'PROCESSING...' : 'CONFIRM SPLIT',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 11.sp,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          )),
        ),
      ),
    );
  }
}

class DashedRectPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final double gap;
  final double borderRadius;

  DashedRectPainter({
    this.color = Colors.grey,
    this.strokeWidth = 1.0,
    this.gap = 5.0,
    this.borderRadius = 12.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..style = PaintingStyle.stroke;

    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, size.width, size.height),
        Radius.circular(borderRadius),
      ));

    final dashPath = Path();
    double distance = 0.0;

    for (final pathMetric in path.computeMetrics()) {
      while (distance < pathMetric.length) {
        final len = gap;
        if (distance + len > pathMetric.length) {
          dashPath.addPath(
            pathMetric.extractPath(distance, pathMetric.length),
            Offset.zero,
          );
        } else {
          dashPath.addPath(
            pathMetric.extractPath(distance, distance + len),
            Offset.zero,
          );
        }
        distance += len * 2;
      }
    }
    canvas.drawPath(dashPath, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Green "NEW" pill for add-on rounds (website: animate-pulse).
class _PulsingNewBadge extends StatefulWidget {
  const _PulsingNewBadge();

  @override
  State<_PulsingNewBadge> createState() => _PulsingNewBadgeState();
}

class _PulsingNewBadgeState extends State<_PulsingNewBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 1, end: 0.5).animate(
        CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: const Color(0xFF10B981),
          borderRadius: BorderRadius.circular(99),
        ),
        child: const Text(
          'NEW',
          style: TextStyle(
            fontSize: 7,
            fontWeight: FontWeight.w900,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}
