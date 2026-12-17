import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:socket_io_client/socket_io_client.dart' as IO;
import '../app/context/AuthContext.dart';
import '../utils/apiConfig.dart';
import 'bluetooth_printer_service.dart';
import 'live_socket.dart';
import 'kot_print_service.dart';
import 'print_dedupe.dart';

/// Signature of the function that actually dispatches a KOT
/// (matches [KotPrintService.printKOT]).
typedef KotPrintFn = Future<void> Function({
  required String orderId,
  required List<dynamic> items,
  bool isAddOn,
  String? tableNumber,
  String? customerName,
  String? restaurantName,
  bool bluetoothOnly,
});

/// Global Auto-KOT engine.
///
/// Mirrors the website's dashboard `layout.js`: a SINGLE socket listener that
/// lives in the dashboard shell (not on the Orders page), so live orders are
/// silently printed no matter which dashboard screen is open.
///
///   new_order       → prints the full order (kitchen items only)
///   order_modified  → prints ONLY the newly added items as an ADD-ON KOT
///
/// The Orders page no longer silent-prints; it only shows the
/// "PRINT KOT" prompt when autoPrintKOT is ON and liveOrderKOT is OFF.
class AutoKotPrintManager {
  final Map<String, dynamic>? Function() readUser;
  final KotPrintFn printKOT;

  /// Returns true when this device already printed the KOT itself
  /// (e.g. order placed via MenuModal) — see [locallyPrintedOrderIds].
  final bool Function(String key) isLocallyPrinted;

  /// True when a thermal printer is paired to THIS device.
  ///
  /// The backend stamps every socket payload with `skipAutoPrint: true` once
  /// it has run its own PrintNode job. That job prints on the PrintNode
  /// printer, which is never the Bluetooth printer attached to this device —
  /// so when this returns true the local ticket still has to be printed.
  final Future<bool> Function() hasLocalPrinter;

  /// Called when an auto-print fails (DashboardLayout surfaces a snackbar).
  void Function(String message)? onPrintError;

  /// Short wait before printing so a KOT printed locally by MenuModal
  /// (whose HTTP response may arrive after the socket event) is registered
  /// in [locallyPrintedOrderIds] first — prevents double printing.
  final Duration localPrintGrace;

  /// Same 25s debounce window the website uses for duplicate socket events.
  final Duration dedupeWindow;

  AutoKotPrintManager({
    required this.readUser,
    required this.printKOT,
    required this.isLocallyPrinted,
    Future<bool> Function()? hasLocalPrinter,
    this.onPrintError,
    this.localPrintGrace = const Duration(milliseconds: 1500),
    this.dedupeWindow = const Duration(seconds: 25),
  }) : hasLocalPrinter = hasLocalPrinter ?? (() async => false);

  /// Key used in [locallyPrintedOrderIds] by MenuModal when it prints
  /// add-on items for an existing order on this device.
  static String addOnLocalKey(String orderId) => 'addon:$orderId';

  /// Dedupe key for a NEW order print. Shared with the FCM background/
  /// terminated print path (see [FirebaseMessagingService]) via
  /// [KotPrintDedupe] so the same ticket is never printed twice just
  /// because both the live socket and a push happened to fire for it.
  static String newOrderPrintKey(String orderId) => '$orderId-new';

  /// Dedupe key for an add-on (order_modified) print. Must be derived from
  /// the SAME order fields on both the socket path and the FCM path so the
  /// two converge on an identical key for the same event.
  ///
  /// The item count deliberately does NOT take part whenever the server gave
  /// us a modification timestamp: the socket payload carries `newItems`
  /// already filtered to kitchen items, while the FCM path re-derives them
  /// from the full order document (which has no `newItems` field) and so
  /// legitimately counts the KDS-off lines too. Keying on the count made the
  /// two paths disagree — e.g. a "1 KDS-on + 1 KDS-off" add-on produced
  /// `-addon-1-…` on the socket and `-addon-2-…` over FCM — so neither claim
  /// saw the other and the ticket printed twice. `updatedAt` changes on every
  /// save, so it identifies the modification on its own.
  static String addOnPrintKey(String orderId, int newItemsCount, dynamic updatedAt) {
    final stamp = _normalizedStamp(updatedAt);
    if (stamp != null) return '$orderId-addon-$stamp';
    return '$orderId-addon-$newItemsCount';
  }

  /// Both paths must reduce `updatedAt` to the same scalar: the socket sends
  /// it straight from the emit payload while the FCM path reads it back from
  /// the REST API, and the two can stringify the same instant differently.
  static int? _normalizedStamp(dynamic updatedAt) {
    if (updatedAt == null) return null;
    if (updatedAt is int) return updatedAt;
    return DateTime.tryParse(updatedAt.toString())?.millisecondsSinceEpoch;
  }

  // Orders this engine auto-printed as NEW — the Orders page checks this on
  // "Accept" so the same order is not printed a second time.
  final Map<String, DateTime> _autoPrintedOrders = {};
  // Table / customer info from new_order, reused for add-on tickets whose
  // socket payload may not carry them.
  final Map<String, Map<String, String?>> _orderMeta = {};

  IO.Socket? _socket;
  SocketKeepAlive? _keepAlive;
  String? _restaurantId;

  /// Room events forwarded to [LiveEvents] so every screen (waiter alerts,
  /// kitchen switch, night menu, table colours…) hears this one always-on
  /// root socket — like the website's single dashboard socket.
  static const List<String> forwardedEvents = [
    'new_order',
    'order_modified',
    'order_updated',
    'order_status_changed',
    'order_cancelled',
    'order_ready',
    'order_acknowledged',
    'table_cleared',
    'waiter_called',
    'kitchen_status_changed',
    'night_menu_changed',
    'print_agent_connected',
    'print_agent_error',
  ];

  String? get connectedRestaurantId => _restaurantId;

  // ─────────────────────────────────────────────────────────────────────────
  // HELPERS
  // ─────────────────────────────────────────────────────────────────────────

  static Map userDataOf(Map? user) =>
      (user != null && user['data'] is Map) ? user['data'] as Map : (user ?? const {});

  static String? restaurantIdOf(Map? user) {
    if (user == null) return null;
    final data = user['data'] is Map ? user['data'] as Map : const {};
    final restaurant = user['restaurant'];
    final id = user['restaurantId'] ??
        data['restaurantId'] ??
        (restaurant is Map ? restaurant['_id'] : restaurant);
    final str = id?.toString();
    return (str == null || str.isEmpty) ? null : str;
  }

  /// Website rule: respect the order-level skipAutoPrint flag if set,
  /// otherwise fall back to the user's liveOrderKOT setting.
  static bool shouldAutoPrint(Map order, Map userData) {
    if (order['skipAutoPrint'] == true) return false;
    if (order['skipAutoPrint'] == false) return true;
    return userData['liveOrderKOT'] == true;
  }

  /// True when [shouldAutoPrint] said no *only* because the backend already
  /// ran its own PrintNode job (`skipAutoPrint: true`, which the server stamps
  /// on every socket payload). A printer paired to this device is not the
  /// PrintNode printer, so that ticket still has to come out here — the caller
  /// confirms with [hasLocalPrinter] and then prints Bluetooth-only.
  static bool needsLocalCopy(Map order, Map userData) =>
      order['skipAutoPrint'] == true && userData['liveOrderKOT'] == true;

  static bool _hasKitchenItems(List items) =>
      items.any((i) => i is Map && i['skipKitchen'] != true);

  static Map? _unwrap(dynamic data) {
    final order = (data is List && data.isNotEmpty) ? data[0] : data;
    return order is Map ? order : null;
  }

  /// True if this engine already auto-printed [orderId] as a new order.
  bool wasAutoPrinted(String orderId) => _autoPrintedOrders.containsKey(orderId);

  Future<bool> _claim(String printKey) => KotPrintDedupe.claim(printKey, dedupeWindow);

  void _prune() {
    final cutoff = DateTime.now().subtract(const Duration(hours: 12));
    _autoPrintedOrders.removeWhere((_, t) => t.isBefore(cutoff));
    if (_orderMeta.length > 500) _orderMeta.clear();
  }

  // ─────────────────────────────────────────────────────────────────────────
  // NEW ORDER HANDLER
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> handleNewOrder(dynamic data) async {
    final order = _unwrap(data);
    if (order == null) return;
    final orderId = order['_id']?.toString() ?? '';
    if (orderId.isEmpty) return;

    final tableNumber = (order['tableNumber'] ?? order['tableName'])?.toString();
    final customerName = order['customerName']?.toString();
    _orderMeta[orderId] = {'tableNumber': tableNumber, 'customerName': customerName};

    final status = order['status'];
    if (status == 'SERVED' || status == 'CANCELLED') return;

    final items = order['items'] is List ? List<dynamic>.from(order['items']) : <dynamic>[];
    if (items.isEmpty || !_hasKitchenItems(items)) return;

    final userData = userDataOf(readUser());
    final autoOk = shouldAutoPrint(order, userData);
    final localCopy = !autoOk && needsLocalCopy(order, userData);
    if (!autoOk && !localCopy) return;
    if (!await _claim(newOrderPrintKey(orderId))) return;

    Future.delayed(localPrintGrace, () async {
      if (isLocallyPrinted(orderId)) {
        debugPrint('⚙️ AutoKOT: $orderId already printed on this device, skipping.');
        return;
      }
      if (localCopy && !await hasLocalPrinter()) {
        debugPrint('⚙️ AutoKOT: backend already printed $orderId and no printer is paired here, skipping.');
        return;
      }
      _autoPrintedOrders[orderId] = DateTime.now();
      _prune();
      await _execute(orderId, items, false, tableNumber, customerName, bluetoothOnly: localCopy);
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // ADD-ON ITEMS (order_modified) HANDLER
  // ─────────────────────────────────────────────────────────────────────────
  Future<void> handleOrderModified(dynamic data) async {
    final order = _unwrap(data);
    if (order == null || order['silent'] == true) return;
    final orderId = order['_id']?.toString() ?? '';
    if (orderId.isEmpty) return;

    final newItems = order['newItems'] is List ? List<dynamic>.from(order['newItems']) : <dynamic>[];
    if (newItems.isEmpty || !_hasKitchenItems(newItems)) return;

    final userData = userDataOf(readUser());
    final autoOk = shouldAutoPrint(order, userData);
    final localCopy = !autoOk && needsLocalCopy(order, userData);
    if (!autoOk && !localCopy) return;
    final printKey = addOnPrintKey(orderId, newItems.length, order['updatedAt']);
    if (!await _claim(printKey)) return;

    final meta = _orderMeta[orderId];
    final tableNumber =
        (order['tableNumber'] ?? order['tableName'] ?? meta?['tableNumber'])?.toString();
    final customerName = (order['customerName'] ?? meta?['customerName'])?.toString();

    Future.delayed(localPrintGrace, () async {
      if (isLocallyPrinted(addOnLocalKey(orderId))) {
        debugPrint('⚙️ AutoKOT: add-on for $orderId already printed on this device, skipping.');
        return;
      }
      if (localCopy && !await hasLocalPrinter()) {
        debugPrint('⚙️ AutoKOT: backend already printed the add-on for $orderId and no printer is paired here, skipping.');
        return;
      }
      // Prints ONLY the new add-on items
      await _execute(orderId, newItems, true, tableNumber, customerName, bluetoothOnly: localCopy);
    });
  }

  Future<void> _execute(
    String orderId,
    List<dynamic> items,
    bool isAddOn,
    String? tableNumber,
    String? customerName, {
    bool bluetoothOnly = false,
  }) async {
    try {
      final user = readUser();
      final restName = user?['restaurants']?[0]?['name'] ??
          user?['data']?['restaurants']?[0]?['name'] ??
          user?['name'];
      await printKOT(
        orderId: orderId,
        items: items,
        isAddOn: isAddOn,
        tableNumber: tableNumber,
        customerName: customerName,
        restaurantName: restName?.toString(),
        bluetoothOnly: bluetoothOnly,
      );
      debugPrint('🖨️ Auto-KOT printed successfully [${isAddOn ? "ADD-ON" : "NEW"}] for $orderId');
    } catch (e) {
      debugPrint('🖨️ KOT Auto-Print Error: $e');
      onPrintError?.call('KOT Print Error: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // SOCKET
  // ─────────────────────────────────────────────────────────────────────────
  void connect(String restaurantId) {
    if (_socket != null && _restaurantId == restaurantId) return;
    disconnect();
    _restaurantId = restaurantId;

    // forceNew: independent from the Orders page connection
    _socket = IO.io(ApiConfig.baseUrl, liveSocketOptions(restaurantId, forceNew: true));
    final socket = _socket!;

    socket.onConnect((_) => debugPrint('✅ AutoKOT socket connected: ${socket.id}'));
    socket.onDisconnect((reason) => debugPrint('❌ AutoKOT socket disconnected: $reason'));
    // KOT printing — unchanged
    socket.on('new_order', handleNewOrder);
    socket.on('order_modified', handleOrderModified);

    // Live orders fix (room check, auth retry, resume refetch)
    _keepAlive = SocketKeepAlive(socket, label: 'root');

    for (final name in forwardedEvents) {
      socket.on(name, (data) => LiveEvents.emit(name, data));
    }
  }

  void disconnect() {
    _keepAlive?.dispose();
    _keepAlive = null;
    for (final name in forwardedEvents) {
      _socket?.off(name);
    }
    _socket?.off('new_order');
    _socket?.off('order_modified');
    _socket?.disconnect();
    _socket?.dispose();
    _socket = null;
    _restaurantId = null;
  }
}

/// App-wide singleton; connected/disconnected by DashboardLayout.
final autoKotPrintManagerProvider = Provider<AutoKotPrintManager>((ref) {
  final manager = AutoKotPrintManager(
    readUser: () => ref.read(authProvider).user,
    printKOT: ({
      required String orderId,
      required List<dynamic> items,
      bool isAddOn = false,
      String? tableNumber,
      String? customerName,
      String? restaurantName,
      bool bluetoothOnly = false,
    }) =>
        ref.read(kotPrintServiceProvider).printKOT(
              orderId: orderId,
              items: items,
              isAddOn: isAddOn,
              tableNumber: tableNumber,
              customerName: customerName,
              restaurantName: restaurantName,
              bluetoothOnly: bluetoothOnly,
            ),
    isLocallyPrinted: (key) => ref.read(locallyPrintedOrderIds).contains(key),
    hasLocalPrinter: () => ref.read(bluetoothPrinterServiceProvider).hasConfiguredPrinter(),
  );
  ref.onDispose(manager.disconnect);
  return manager;
});
