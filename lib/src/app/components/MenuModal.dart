import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../context/AuthContext.dart';
import '../../utils/apiClient.dart';
import '../../utils/order_edit_auth.dart';
import '../../services/kot_print_service.dart';
import '../../services/auto_kot_print_service.dart';
import 'customer_details.dart';

class MenuModal extends ConsumerStatefulWidget {
  final Map<String, dynamic>? table;
  final VoidCallback onClose;
  final Function(dynamic)? onOrderPlaced;
  final Map<String, dynamic>? sendAppendOrder;
  final Function(List<dynamic>)? onCartConfirmed;
  /// Table Management "CREATE ORDER": no table, customer toggle forced on.
  final bool isPickup;

  const MenuModal({
    this.table,
    required this.onClose,
    this.onOrderPlaced,
    this.sendAppendOrder,
    this.onCartConfirmed,
    this.isPickup = false,
    super.key,
  });

  @override
  ConsumerState<MenuModal> createState() => _MenuModalState();
}

class _MenuModalState extends ConsumerState<MenuModal> {
  bool _isLoading = true;
  bool _isSubmitting = false;

  List<dynamic> _categories = [];
  List<dynamic> _allItems = [];
  String _selectedCategory = 'All';
  String _searchQuery = "";
  late TextEditingController _searchController;
  final Map<String, TextEditingController> _noteControllers = {};
  final Map<String, String> _notesByItemId = {};

  TextEditingController _getNoteController(String id, String initial) {
    if (!_noteControllers.containsKey(id)) {
      _noteControllers[id] = TextEditingController(text: initial);
    }
    return _noteControllers[id]!;
  }

  String _formatTime(dynamic dateVal) {
    if (dateVal == null) return '';
    DateTime? dt;
    if (dateVal is DateTime) {
      dt = dateVal.toLocal();
    } else if (dateVal is int) {
      dt = DateTime.fromMillisecondsSinceEpoch(dateVal).toLocal();
    } else {
      final str = dateVal.toString().trim();
      if (str.isEmpty) return '';
      final intVal = int.tryParse(str);
      if (intVal != null && str.length >= 10) {
        dt = DateTime.fromMillisecondsSinceEpoch(str.length == 10 ? intVal * 1000 : intVal).toLocal();
      } else {
        dt = DateTime.tryParse(str)?.toLocal();
      }
    }
    if (dt == null) return '';
    final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final minute = dt.minute.toString().padLeft(2, '0');
    final amPm = dt.hour >= 12 ? 'pm' : 'am';
    return '$hour:$minute $amPm';
  }

  Map<String, dynamic> _cart = {};
  Map<String, dynamic> _existingItems = {};
  Map<String, int> _originalQuantities = {};

  String? _mode;
  bool _nameEnabled = false;
  final TextEditingController _customerNameCtrl = TextEditingController();
  final TextEditingController _customerPhoneCtrl = TextEditingController();

  bool _postOrderModal = false;
  Map<String, dynamic>? _createdOrderRef;
  bool _paymentProcessing = false;
  bool _showQR = false;
  Map<String, dynamic>? _qrData;

  bool _mobileSheetExpanded = false;

  bool get _isExistingOrder => widget.sendAppendOrder != null && widget.sendAppendOrder!['currentOrderId'] != null;

  /// Website: the customer toggle and fields only exist for brand-new orders.
  bool get _showCustomerSection => widget.sendAppendOrder == null && widget.onCartConfirmed == null;

  /// Mirrors JS: canPrintKOT = user.autoPrintKOT || user.liveOrderKOT
  bool get _canPrintKOT {
    final user = ref.read(authProvider).user;
    final userData = (user != null && user['data'] is Map) ? user['data'] : (user ?? {});
    return userData['autoPrintKOT'] == true || userData['liveOrderKOT'] == true;
  }

  /// Looks up the live KDS flag for a menu item by id, from [_allItems].
  /// Items the menu list doesn't have (or with no flag at all) default to
  /// KDS ON, matching the backend's `skipKitchen !== true` filter.
  bool _menuItemSkipKitchen(String? menuItemId) {
    if (menuItemId == null || menuItemId.isEmpty) return false;
    final match = _allItems.firstWhere(
      (m) => (m is Map && (m['_id'] ?? '').toString() == menuItemId),
      orElse: () => null,
    );
    return match is Map && match['skipKitchen'] == true;
  }

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _initPreferences();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initRoleAndData();
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    for (var c in _noteControllers.values) {
      c.dispose();
    }
    _notesByItemId.clear();
    _customerNameCtrl.dispose();
    _customerPhoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _initPreferences() async {
    // Pickup orders always start with the customer fields on.
    if (widget.isPickup) {
      setState(() => _nameEnabled = true);
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _nameEnabled = prefs.getBool('customerDetailsEnabled') ?? false;
    });
  }

  Future<void> _toggleCustomerDetails() async {
    final next = !_nameEnabled;
    setState(() {
      _nameEnabled = next;
      if (!next) {
        _customerNameCtrl.clear();
        _customerPhoneCtrl.clear();
      }
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('customerDetailsEnabled', next);
  }

  /// A picked suggestion fills the name, and the phone only when it is known,
  /// so a phone the user already typed is kept.
  void _onCustomerPicked(CustomerSuggestion c) {
    _customerNameCtrl.value = TextEditingValue(
      text: c.name,
      selection: TextSelection.collapsed(offset: c.name.length),
    );
    if (c.phone != null) _customerPhoneCtrl.text = c.phone!;
  }

  Future<void> _initRoleAndData() async {
    final user = ref.read(authProvider).user;
    if (user == null || user['restaurantId'] == null) return;

    try {
      final res = await apiFetch('/api/restaurants/${user['restaurantId']}/context');
      setState(() {
        if (res['orgMode'] == 'quick') {
          _mode = 'quick';
        } else if (res['businessType'] == 'FOOD_TRUCK') {
          _mode = 'foodtruck';
        } else {
          _mode = 'restaurant';
        }
      });
    } catch (e) {
      setState(() {
        _mode = user['businessType'] == 'FOOD_TRUCK' ? 'foodtruck' : 'restaurant';
      });
    }

    await _fetchMenu(user['restaurantId']);

    if (_isExistingOrder) {
      if (widget.sendAppendOrder!['items'] != null && (widget.sendAppendOrder!['items'] as List).isNotEmpty) {
        _loadExistingItemsFromOrder(widget.sendAppendOrder!);
      } else {
        await _fetchExistingOrderFromLive(widget.sendAppendOrder!['currentOrderId']);
      }
    }
  }

  Future<void> _fetchMenu(String restaurantId) async {
    setState(() => _isLoading = true);
    try {
      final data = await apiFetch('/api/public/menu/$restaurantId');
      if (mounted) {
        setState(() {
          _categories = data['categories'] ?? [];
          _allItems = data['items'] ?? [];
        });
      }
    } catch (e) {
      debugPrint('Failed to load menu: $e');
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _fetchExistingOrderFromLive(String orderId) async {
    try {
      final res = await apiFetch('/api/admin/orders/live?t=${DateTime.now().millisecondsSinceEpoch}');
      if (res is List) {
        final order = res.firstWhere(
          (o) => (o is Map && (o['_id'] ?? '').toString() == orderId.toString()),
          orElse: () => null,
        );
        if (order != null) {
          _loadExistingItemsFromOrder(order is Map<String, dynamic> ? order : Map<String, dynamic>.from(order as Map));
          return;
        }
      }
      final singleRes = await apiFetch('/api/admin/orders/$orderId');
      if (singleRes is Map) {
        final orderData = singleRes['order'] is Map ? singleRes['order'] : singleRes;
        _loadExistingItemsFromOrder(Map<String, dynamic>.from(orderData as Map));
      }
    } catch (e) {
      debugPrint('Failed to load live order: $e');
    }
  }

  void _loadExistingItemsFromOrder(Map<String, dynamic> order) {
    final items = order['items'] as List<dynamic>? ?? [];
    Map<String, dynamic> map = {};
    Map<String, int> origQty = {};
    final orderCreatedAt = order['createdAt'] ?? order['orderTime'] ?? order['date'];
    for (var i in items) {
      final id = (i['_id'] ?? '').toString();
      final quantity = i['quantity'] is int ? i['quantity'] as int : (i['quantity'] as double?)?.toInt() ?? 0;
      final existingNote = (i['note'] ??
              i['notes'] ??
              i['instruction'] ??
              i['instructions'] ??
              i['specialInstructions'] ??
              (i['item'] is Map ? (i['item']['note'] ?? i['item']['notes'] ?? i['item']['instruction']) : null) ??
              '')
          .toString()
          .trim();
      final itemTime = i['addedAt'] ?? i['createdAt'] ?? orderCreatedAt;
      map[id] = {
        '_id': id,
        'itemRefId': i['item']?['_id'],
        'name': i['item']?['branchName'] ?? i['name'] ?? '',
        'basePrice': (i['item']?['branchPrice'] ?? i['basePrice'] ?? 0).toDouble(),
        'quantity': quantity,
        'note': existingNote,
        'notes': existingNote,
        'instruction': existingNote,
        'addedAt': itemTime,
        'createdAt': itemTime,
      };
      origQty[id] = quantity;
    }
    setState(() {
      _existingItems = map;
      _originalQuantities = origQty;
    });
  }

  void _updateQuantity(Map<String, dynamic> item, int delta) {
    setState(() {
      final id = (item['_id'] ?? '').toString();
      int qty = _cart.containsKey(id) ? (_cart[id]['quantity'] as int) : 0;
      int nextQty = qty + delta;
      if (nextQty <= 0) {
        _cart.remove(id);
        _noteControllers[id]?.dispose();
        _noteControllers.remove(id);
        _notesByItemId.remove(id);
      } else {
        final currentNote = _notesByItemId[id] ??
            (_noteControllers[id]?.text.trim().isNotEmpty == true
                ? _noteControllers[id]!.text.trim()
                : (_cart[id]?['note'] ?? '').toString());
        _cart[id] = {
          ...item,
          '_id': id,
          'quantity': nextQty,
          'note': currentNote,
          'notes': currentNote,
          'instruction': currentNote,
        };
      }
    });
  }

  void _updateExistingQuantity(String lineId, int delta) {
    // OWNER REQUEST 2026-12-05: "Operations only" managers cannot change the
    // quantity of items already ordered (going down to 0 = removing the item is
    // unchanged). They can add more from the menu as a new round.
    final cur = _existingItems[lineId];
    if (cur != null &&
        !canEditOrderQty(ref.read(authProvider).user) &&
        math.max(0, (cur['quantity'] as int) + delta) > 0) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        duration: const Duration(milliseconds: 3500),
        content: Text(delta > 0
            ? 'To add more, add this item from the menu. Only the owner / Full manager can change quantity.'
            : 'Only the owner / Full access manager can change quantity.'),
      ));
      return;
    }
    setState(() {
      if (!_existingItems.containsKey(lineId)) return;
      final line = _existingItems[lineId];
      int nextQty = (line['quantity'] as int) + delta;
      if (nextQty <= 0) {
        _existingItems.remove(lineId);
      } else {
        _existingItems[lineId] = {...line, 'quantity': nextQty};
      }
    });
  }

  void _removeExistingLine(String lineId) {
    setState(() {
      _existingItems.remove(lineId);
    });
  }

  bool _hasAnyChanges() {
    if (_cart.isNotEmpty) return true;
    for (var line in _existingItems.values) {
      final id = line['_id'];
      if (_originalQuantities[id] != line['quantity']) return true;
    }
    for (var id in _originalQuantities.keys) {
      if (!_existingItems.containsKey(id)) return true;
    }
    return false;
  }

  double _newItemsTotal() {
    double total = 0;
    for (var item in _cart.values) {
      total += (item['basePrice'] ?? 0) * (item['quantity'] ?? 0);
    }
    return total;
  }

  double _existingItemsTotal() {
    double total = 0;
    for (var item in _existingItems.values) {
      total += (item['basePrice'] ?? 0) * (item['quantity'] ?? 0);
    }
    return total;
  }

  double _totalPrice() => _newItemsTotal() + _existingItemsTotal();

  int _totalItemQuantity() {
    int total = 0;
    for (var item in _cart.values) {
      total += item['quantity'] as int;
    }
    for (var item in _existingItems.values) {
      total += item['quantity'] as int;
    }
    return total;
  }

  /// Mirrors JS handleSendOrder(shouldPrintKOT).
  /// shouldPrintKOT=true  → place/save order AND print KOT
  /// shouldPrintKOT=false → place/save order silently (no KOT)
  Future<void> _handleSendOrder({bool shouldPrintKOT = true}) async {
    if (_isSubmitting) return;
    // "View Only Orders" account: cannot create orders or add / edit items
    // (the server refuses too, with 403 VIEW_ONLY_ORDERS).
    if (blockIfViewOnly(context, ref.read(authProvider).user)) return;

    if (widget.onCartConfirmed != null) {
      if (_cart.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Your cart is empty")));
        return;
      }
      for (final entry in _cart.entries) {
        final idStr = entry.key;
        final note = _notesByItemId[idStr] ?? _noteControllers[idStr]?.text.trim() ?? '';
        if (note.isNotEmpty) {
          entry.value['note'] = note;
          entry.value['notes'] = note;
          entry.value['instruction'] = note;
        }
      }
      widget.onCartConfirmed!(_cart.values.toList());
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      // ─── EXISTING ORDER (append / update) ───────────────────────────────
      if (_isExistingOrder) {
        if (!_hasAnyChanges()) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("No changes to save")));
          setState(() => _isSubmitting = false);
          return;
        }

        final orderId = widget.sendAppendOrder!['currentOrderId'] as String;

        // This device prints the add-on KOT itself below, so register it
        // BEFORE the API calls — the global auto-KOT (order_modified) then
        // skips it instead of printing the same add-on twice.
        if (shouldPrintKOT) {
          final printedIds = ref.read(locallyPrintedOrderIds.notifier);
          final key = AutoKotPrintManager.addOnLocalKey(orderId);
          printedIds.add(key);
          Future.delayed(const Duration(seconds: 30), () => printedIds.remove(key));
        }

        // Identify removed lines
        final removedIds = _originalQuantities.keys
            .where((id) => !_existingItems.containsKey(id))
            .toList();

        // Lines whose quantity was REDUCED (not zeroed)
        final reducedLines = _existingItems.values.where((line) {
          final orig = _originalQuantities[line['_id']];
          return orig != null && line['quantity'] < orig && line['quantity'] > 0;
        }).toList();

        // Lines whose quantity was INCREASED → these go on the KOT
        final increasedLines = _existingItems.values.where((line) {
          final orig = _originalQuantities[line['_id']];
          return orig != null && line['quantity'] > orig;
        }).toList();

        // New cart items being appended
        final newCartItems = _cart.values.map((i) {
          final idStr = (i['_id'] ?? '').toString();
          final note = _notesByItemId[idStr]?.isNotEmpty == true
              ? _notesByItemId[idStr]!
              : (_noteControllers[idStr]?.text.trim().isNotEmpty == true
                  ? _noteControllers[idStr]!.text.trim()
                  : ((i['note'] ?? i['notes'] ?? i['instruction'] ?? '').toString().trim()));
          return {
            'itemId': idStr,
            'quantity': i['quantity'],
            'isUpsell': false,
            'note': note,
            'notes': note,
            'instruction': note,
          };
        }).toList();

        // Build KOT items: only the delta (increased units)
        final updatedKOTItems = <Map<String, dynamic>>[];
        for (final line in increasedLines) {
          final originalQty = _originalQuantities[line['_id']] ?? 0;
          final delta = (line['quantity'] as int) - originalQty;
          if (delta > 0) {
            updatedKOTItems.add({
              'item': {'branchName': line['name']},
              'quantity': delta,
              'skipKitchen': _menuItemSkipKitchen(line['itemRefId']?.toString()),
              if (line['note'] != null && line['note'].toString().trim().isNotEmpty)
                'note': line['note'].toString().trim(),
            });
          }
        }

        // QUANTITY CHANGES: owner / Full manager must type their own password
        // (asked once, kept 2 min) — server: middleware/orderEditAuth.js
        String editPassword = '';
        if (reducedLines.isNotEmpty || increasedLines.isNotEmpty) {
          if (!canEditOrderQty(ref.read(authProvider).user)) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              duration: Duration(milliseconds: 3500),
              content: Text('Only the owner / Full access manager can change quantity.'),
            ));
            setState(() => _isSubmitting = false);
            return;
          }
          final pwd = await getEditPassword(context);
          if (pwd == null) {
            if (mounted) setState(() => _isSubmitting = false);
            return; // cancelled
          }
          editPassword = pwd;
        }

        // Apply quantity changes (reduced AND increased — the website saves
        // both; increases used to be printed on the KOT but never saved).
        for (final line in [...reducedLines, ...increasedLines]) {
          try {
            await apiFetch('/api/orders/$orderId/update-item', method: 'PATCH', data: {
              'lineId': line['_id'],
              'quantity': line['quantity'],
              'skipAutoPrint': !shouldPrintKOT,
              'editPassword': editPassword,
            });
          } catch (qtyErr) {
            if (isEditPasswordError(qtyErr)) forgetEditPassword();
            rethrow;
          }
        }

        // Append brand-new items from cart
        dynamic updatedOrder;
        if (newCartItems.isNotEmpty) {
          updatedOrder = await apiFetch('/api/orders/append-items', method: 'PUT', data: {
            'orderId': orderId,
            'items': newCartItems,
            'placedBy': 'STAFF',
            'skipAutoPrint': !shouldPrintKOT,
          });
        }

        // Remove fully-deleted lines
        for (final lineId in removedIds) {
          await apiFetch('/api/admin/orders/$orderId/remove-item', method: 'PATCH', data: {
            'itemId': lineId,
          });
        }

        // ── KOT for quantity-increased existing items ──
        if (shouldPrintKOT && updatedKOTItems.isNotEmpty) {
          try {
            final kotService = ref.read(kotPrintServiceProvider);
            await kotService.printKOT(
              orderId: orderId,
              items: updatedKOTItems,
              isAddOn: true,
              tableNumber: widget.table?['tableName']?.toString(),
              restaurantName: ref.read(authProvider).user?['organizationName']?.toString(),
            );
          } catch (e) {
            debugPrint('⚠️ KOT print error (increased items): $e');
          }
        }

        // ── KOT for newly appended cart items ──
        if (shouldPrintKOT && updatedOrder != null && _cart.isNotEmpty) {
          try {
            // The backend response's `addedItems` carries the authoritative,
            // DB-sourced `skipKitchen` for exactly the items just added (and
            // only the newly-added quantity, not any pre-existing quantity
            // on the same line) — the public menu list used to build `_cart`
            // has no KDS field at all, so it must never be trusted for this.
            final backendAdded = (updatedOrder is Map && updatedOrder['addedItems'] is List)
                ? List<dynamic>.from(updatedOrder['addedItems'])
                : null;
            final newOrderItems = backendAdded ?? _cart.values.map((i) {
              final idStr = (i['_id'] ?? '').toString();
              final note = _notesByItemId[idStr]?.isNotEmpty == true
                  ? _notesByItemId[idStr]!
                  : (_noteControllers[idStr]?.text.trim().isNotEmpty == true
                      ? _noteControllers[idStr]!.text.trim()
                      : ((i['note'] ?? i['notes'] ?? i['instruction'] ?? '').toString().trim()));
              return {
                'item': {'branchName': i['name'] ?? ''},
                'name': i['name'] ?? '',
                'quantity': i['quantity'],
                'skipKitchen': _menuItemSkipKitchen(idStr),
                if (note.isNotEmpty) 'note': note,
                if (note.isNotEmpty) 'instruction': note,
              };
            }).toList();
            final kotService = ref.read(kotPrintServiceProvider);
            await kotService.printKOT(
              orderId: orderId,
              items: newOrderItems,
              isAddOn: true,
              tableNumber: widget.table?['tableName']?.toString(),
              restaurantName: ref.read(authProvider).user?['organizationName']?.toString(),
            );
          } catch (e) {
            debugPrint('⚠️ KOT print error (appended items): $e');
          }
        }

        if (mounted) {
          if (widget.onOrderPlaced != null && updatedOrder != null) {
            final parsedOrder = updatedOrder is Map
                ? (updatedOrder['data'] ?? updatedOrder['order'] ?? updatedOrder)
                : updatedOrder;
            widget.onOrderPlaced!(parsedOrder);
          }
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Order updated successfully!'), backgroundColor: Colors.green),
          );
          setState(() {
            _cart = {};
            _notesByItemId.clear();
          });
          Future.delayed(const Duration(milliseconds: 300), widget.onClose);
        }
        return;
      }

      // ─── NEW ORDER ──────────────────────────────────────────────────────
      if (_cart.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Your cart is empty")));
        setState(() => _isSubmitting = false);
        return;
      }

      final Map<String, dynamic> payload = {
        'items': _cart.values.map((i) {
          final idStr = (i['_id'] ?? '').toString();
          final note = _notesByItemId[idStr]?.isNotEmpty == true
              ? _notesByItemId[idStr]!
              : (_noteControllers[idStr]?.text.trim().isNotEmpty == true
                  ? _noteControllers[idStr]!.text.trim()
                  : ((i['note'] ?? i['notes'] ?? i['instruction'] ?? '').toString().trim()));
          return {
            'itemId': idStr,
            'quantity': i['quantity'],
            'isUpsell': false,
            'note': note,
            'notes': note,
            'instruction': note,
          };
        }).toList(),
        'placedBy': 'STAFF',
        'skipAutoPrint': !shouldPrintKOT,
      };

      final customerName = _nameEnabled ? _customerNameCtrl.text.trim() : '';
      final customerPhone = _nameEnabled ? _customerPhoneCtrl.text.trim() : '';
      final String? phoneOrNull = customerPhone.isEmpty ? null : customerPhone;

      if (widget.isPickup || _mode == 'quick' || _mode == 'foodtruck') {
        payload['paymentMode'] = 'POSTPAID';
        payload['customerName'] = customerName.isEmpty ? 'Guest' : customerName;
        payload['customerPhone'] = phoneOrNull;
      } else if (_mode == 'restaurant') {
        // No table (Live Orders "Create Order") → the backend makes it a pickup.
        if (widget.table != null) {
          payload['tableId'] = widget.table?['_id'];
          payload['tableNumber'] = widget.table?['tableName'];
        }
        // The website hard-codes "NA" here and drops the typed phone; send it.
        payload['customerPhone'] = phoneOrNull;
        payload['paymentMode'] = 'POSTPAID';
        if (_nameEnabled) {
          payload['customerName'] = customerName.isEmpty ? 'Guest' : customerName;
        }
      }

      final res = await apiFetch('/api/orders', method: 'POST', data: payload);

      dynamic createdOrder;
      if (res is Map) {
        createdOrder = res['data'] ?? res['order'] ?? res;
      } else if (res is List && res.isNotEmpty) {
        createdOrder = res[0];
      } else {
        createdOrder = res;
      }

      // ── KOT for new order ──
      if (shouldPrintKOT && createdOrder != null) {
        final orderId = (createdOrder['_id'] ?? '').toString();
        // Register this orderId as locally-printed BEFORE the print call so
        // the socket handler (liveOrderKOT / autoPrintKOT) skips it and
        // doesn't fire a second KOT for the same order.
        if (orderId.isNotEmpty) {
          ref.read(locallyPrintedOrderIds.notifier).add(orderId);
          // Auto-remove after 30 s to avoid unbounded memory growth
          Future.delayed(const Duration(seconds: 30), () {
            if (mounted) {
              ref.read(locallyPrintedOrderIds.notifier).remove(orderId);
            }
          });
        }
        try {
          final items = (createdOrder['items'] as List<dynamic>?) ?? _cart.values.toList();
          final kotService = ref.read(kotPrintServiceProvider);
          await kotService.printKOT(
            orderId: orderId,
            items: items,
            isAddOn: false,
            tableNumber: widget.table?['tableName']?.toString() ??
                createdOrder['tableNumber']?.toString(),
            customerName: createdOrder['customerName']?.toString(),
            restaurantName: ref.read(authProvider).user?['organizationName']?.toString(),
          );
        } catch (e) {
          debugPrint('⚠️ KOT print error (new order): $e');
        }
      }

      if (mounted) {
        if (widget.onOrderPlaced != null) widget.onOrderPlaced!(createdOrder);

        if (_mode == 'foodtruck') {
          setState(() {
            _createdOrderRef = createdOrder;
            _postOrderModal = true;
            _isSubmitting = false;
          });
          return;
        }

        setState(() => _cart = {});
        Future.delayed(const Duration(milliseconds: 800), widget.onClose);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Order failed: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  void _resetAndClose() {
    setState(() {
      _postOrderModal = false;
      _createdOrderRef = null;
      _cart = {};
      _customerNameCtrl.clear();
      _customerPhoneCtrl.clear();
    });
    widget.onClose();
  }

  Future<void> _handlePostOrderPayment(String method) async {
    if (method == 'PAY_LATER') {
      _resetAndClose();
      return;
    }
    try {
      setState(() => _paymentProcessing = true);
      await apiFetch('/api/admin/orders/collect-payment', method: 'PATCH', data: {
        'orderId': _createdOrderRef!['_id'],
        'paymentMethod': method,
      });

      if (method == 'UPI') {
        try {
          final res = await apiFetch('/api/restaurants/payment');
          if (res['payment'] != null && res['payment']['qrImageUrl'] != null) {
            setState(() {
              _qrData = res['payment'];
              _postOrderModal = false;
              _showQR = true;
            });
            return;
          }
        } catch (_) {}
      }
      _resetAndClose();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Payment failed: $e'), backgroundColor: Colors.red));
      }
    } finally {
      if (mounted) setState(() => _paymentProcessing = false);
    }
  }

  /// withPrint=true → "Place Order + KOT", withPrint=false → "Save Order" / "Place Order"
  String _confirmButtonLabel({bool withPrint = false}) {
    if (_isSubmitting) {
      return _isExistingOrder ? "SAVING..." : "PLACING...";
    }
    if (widget.onCartConfirmed != null) return "✅ DONE — ADD TO ORDER";
    if (withPrint) return _isExistingOrder ? "SAVE + PRINT KOT" : "PLACE ORDER + KOT";
    return _isExistingOrder ? "SAVE ORDER" : "PLACE ORDER";
  }

  bool _isSubmitDisabled() {
    if (_isSubmitting) return true;
    if (_isExistingOrder) return !_hasAnyChanges();
    return _cart.isEmpty;
  }

  @override
  Widget build(BuildContext context) {
    List<dynamic> filteredItems = [];
    if (_searchQuery.trim().isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      filteredItems = _allItems.where((i) => (i['name'] ?? '').toLowerCase().contains(q)).toList();
    } else if (_selectedCategory != 'All') {
      filteredItems = _allItems.where((i) => i['category'] == _selectedCategory).toList();
    } else {
      filteredItems = _allItems;
    }

    final showOrderPanel = widget.onCartConfirmed == null;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Container(
        width: double.infinity,
        height: double.infinity,
        color: Colors.white,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isWide = constraints.maxWidth >= 800;

            return Stack(
              children: [
                Column(
                  children: [
                    _buildHeader(),
                    if (_nameEnabled && _showCustomerSection)
                      _buildCustomerDetailsInputs(),
                    Expanded(
                      child: isWide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    children: [
                                      _buildSearchAndCategories(),
                                      Expanded(
                                        child: _buildItemsGrid(
                                          filteredItems,
                                          isWide: true,
                                          constraints: constraints,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                _buildWideOrderPanel(constraints),
                              ],
                            )
                          : Column(
                              children: [
                                _buildSearchAndCategories(),
                                Expanded(
                                  child: _buildItemsGrid(
                                    filteredItems,
                                    isWide: false,
                                    constraints: constraints,
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),

                if (!isWide && showOrderPanel && (_cart.isNotEmpty || _existingItems.isNotEmpty))
                  _buildBottomSheet(),

                if (!isWide && widget.onCartConfirmed != null && _cart.isNotEmpty)
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: Container(
                      padding: EdgeInsets.all(24.r),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.vertical(top: Radius.circular(32.r)),
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.1), blurRadius: 40)],
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text("SELECTED", style: TextStyle(fontSize: 10.sp, fontWeight: FontWeight.w900, color: Colors.grey, letterSpacing: 1)),
                              Text("₹${_newItemsTotal()}", style: TextStyle(fontSize: 24.sp, fontWeight: FontWeight.w900, color: Colors.black)),
                            ],
                          ),
                          ElevatedButton(
                            onPressed: () => _handleSendOrder(shouldPrintKOT: false),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: Colors.green,
                              foregroundColor: Colors.white,
                              padding: EdgeInsets.symmetric(horizontal: 40.w, vertical: 16.h),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16.r)),
                            ),
                            child: Text(_confirmButtonLabel(withPrint: false), style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, letterSpacing: 1)),
                          ),
                        ],
                      ),
                    ),
                  ),

                if (_postOrderModal && _createdOrderRef != null)
                  _buildPostOrderModal(),

                if (_showQR && _qrData != null)
                  _buildQRModal(),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(bottom: BorderSide(color: Colors.grey.shade100)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              GestureDetector(
                onTap: widget.onClose,
                child: Container(
                  padding: EdgeInsets.all(8.r),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(LucideIcons.arrowLeft, size: 18.sp),
                ),
              ),
              SizedBox(width: 12.w),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.onCartConfirmed != null
                        ? "ADD ITEMS TO VOICE ORDER"
                        : _isExistingOrder
                            ? "TABLE ${widget.table?['tableName'] ?? widget.sendAppendOrder?['customerName'] ?? ""}"
                            : _mode == "restaurant"
                                ? (widget.table == null ? "PICKUP ORDER" : "TABLE ${widget.table?['tableName'] ?? ""}")
                                : "QUICK ORDER",
                    style: TextStyle(
                      fontSize: 16.sp,
                      fontWeight: FontWeight.w900,
                      color: Colors.black,
                      letterSpacing: -0.5,
                    ),
                  ),
                  if (widget.onCartConfirmed != null)
                    Text(
                      "SELECT ITEMS → TAP DONE TO ADD",
                      style: TextStyle(
                        fontSize: 8.sp,
                        fontWeight: FontWeight.bold,
                        color: Colors.orange,
                        letterSpacing: 1,
                      ),
                    ),
                  if (_isExistingOrder && widget.onCartConfirmed == null)
                    Text(
                      "ORDER #${widget.sendAppendOrder!['currentOrderId']?.toString().substring(widget.sendAppendOrder!['currentOrderId'].toString().length - 4).toUpperCase()} — EDITING",
                      style: TextStyle(
                        fontSize: 8.sp,
                        fontWeight: FontWeight.bold,
                        color: Colors.deepOrange,
                        letterSpacing: 1,
                      ),
                    ),
                ],
              ),
            ],
          ),
          Row(
            children: [
              if (_showCustomerSection)
                Tooltip(
                  message: _nameEnabled ? "Hide customer name & phone" : "Add customer name & phone to this order",
                  child: GestureDetector(
                    onTap: _toggleCustomerDetails,
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
                      decoration: BoxDecoration(
                        color: _nameEnabled ? Colors.orange.shade50 : Colors.grey.shade50,
                        border: Border.all(color: _nameEnabled ? Colors.orange.shade200 : Colors.grey.shade200),
                        borderRadius: BorderRadius.circular(12.r),
                      ),
                      child: Row(
                        children: [
                          Icon(LucideIcons.user, size: 13.sp, color: _nameEnabled ? Colors.orange : Colors.grey),
                          // Website: label hidden below 640px (hidden sm:inline)
                          if (MediaQuery.sizeOf(context).width >= 640) ...[
                            SizedBox(width: 6.w),
                            Text(
                              _nameEnabled ? "CUSTOMER ON" : "ADD CUSTOMER",
                              style: TextStyle(
                                fontSize: 9.sp,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.5,
                                color: _nameEnabled ? Colors.orange.shade700 : Colors.grey.shade600,
                              ),
                            ),
                          ],
                          SizedBox(width: 6.w),
                          Icon(_nameEnabled ? LucideIcons.toggleRight : LucideIcons.toggleLeft, size: 16.sp, color: _nameEnabled ? Colors.orange : Colors.grey),
                        ],
                      ),
                    ),
                  ),
                ),
              SizedBox(width: 8.w),
              GestureDetector(
                onTap: widget.onClose,
                child: Padding(
                  padding: EdgeInsets.all(8.r),
                  child: Icon(LucideIcons.x, size: 24.sp, color: Colors.grey),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCustomerDetailsInputs() {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.grey.shade100)),
      ),
      // Both fields suggest past customers; a pick fills name and phone.
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _buildCustomerInput(
              hint: 'Customer Name (optional)',
              icon: LucideIcons.user,
              controller: _customerNameCtrl,
              autofocus: true,
            ),
          ),
          SizedBox(width: 12.w),
          Expanded(
            child: _buildCustomerInput(
              hint: 'Phone (optional)',
              icon: LucideIcons.phone,
              controller: _customerPhoneCtrl,
              keyboardType: TextInputType.phone,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCustomerInput({
    required String hint,
    required IconData icon,
    required TextEditingController controller,
    TextInputType? keyboardType,
    bool autofocus = false,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(12.r),
      ),
      child: CustomerSuggestField(
        controller: controller,
        autofocus: autofocus,
        keyboardType: keyboardType,
        onSelected: _onCustomerPicked,
        style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.bold),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: Colors.grey.shade400),
          prefixIcon: Icon(icon, size: 14.sp, color: Colors.grey.shade400),
          border: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
        ),
      ),
    );
  }

  Widget _buildSearchAndCategories() {
    return Container(
      color: Colors.white,
      padding: EdgeInsets.all(16.w),
      child: Column(
        children: [
          Container(
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              borderRadius: BorderRadius.circular(12.r),
            ),
            child: TextField(
              controller: _searchController,
              onChanged: (val) => setState(() => _searchQuery = val),
              style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.bold),
              decoration: InputDecoration(
                hintText: "Search items...",
                hintStyle: TextStyle(color: Colors.grey.shade400),
                prefixIcon: Icon(LucideIcons.search, size: 16.sp, color: Colors.grey.shade400),
                suffixIcon: _searchQuery.isNotEmpty
                    ? IconButton(
                        icon: Icon(LucideIcons.x, size: 16.sp, color: Colors.grey.shade400),
                        onPressed: () {
                          setState(() {
                            _searchQuery = "";
                            _searchController.clear();
                          });
                        },
                      )
                    : null,
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
              ),
            ),
          ),
          SizedBox(height: 12.h),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                _buildCategoryPill('All', 'ALL'),
                ..._categories.map((cat) => _buildCategoryPill(cat['_id'], cat['name'])),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemsGrid(
    List<dynamic> filteredItems, {
    required bool isWide,
    required BoxConstraints constraints,
  }) {
    return Container(
      color: Colors.grey.shade50,
      // Mobile: the room for the bottom cart sheet is scroll padding inside the
      // grid (below), not a fixed empty band under it, so items fill the screen.
      padding: EdgeInsets.symmetric(horizontal: 16.w).copyWith(
        bottom: isWide ? 24.h : 0,
      ),
      child: _isLoading
          ? const Center(child: CircularProgressIndicator(color: Colors.orange))
          : filteredItems.isEmpty
              ? const Center(
                  child: Text('No items found', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey)),
                )
              : GridView.builder(
                  padding: EdgeInsets.only(top: 8.h, bottom: isWide ? 0 : 140.h),
                  physics: const BouncingScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: isWide ? 220.0 : 200.0,
                    mainAxisExtent: math.max(88.0, 90.h),
                    mainAxisSpacing: 10.h,
                    crossAxisSpacing: 10.w,
                  ),
                  itemCount: filteredItems.length,
                  itemBuilder: (ctx, idx) {
                    final item = filteredItems[idx];
                    final qty = _cart[item['_id']]?['quantity'] ?? 0;
                    return Container(
                      padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 8.h),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12.r),
                        border: Border.all(
                          color: qty > 0 ? const Color(0xFFFF5C00) : Colors.grey.shade200,
                          width: qty > 0 ? 1.5 : 1.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.03),
                            blurRadius: 4,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // Item Name (takes full width of card)
                          Text(
                            (item['name'] ?? '').toString().toUpperCase(),
                            style: TextStyle(
                              fontSize: 10.5.sp,
                              fontWeight: FontWeight.w800,
                              color: Colors.black87,
                              height: 1.15,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          // Bottom row: Price on left, Add/Qty on right
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Text(
                                '₹${item['basePrice']}',
                                style: TextStyle(
                                  fontSize: 13.sp,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.blueGrey.shade800,
                                ),
                              ),
                              if (qty > 0)
                                Container(
                                  decoration: BoxDecoration(
                                    color: Colors.black87,
                                    borderRadius: BorderRadius.circular(8.r),
                                  ),
                                  padding: EdgeInsets.symmetric(horizontal: 4.w, vertical: 3.h),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      GestureDetector(
                                        onTap: () => _updateQuantity(item, -1),
                                        child: Padding(
                                          padding: EdgeInsets.all(2.r),
                                          child: Icon(LucideIcons.minus, size: 12.sp, color: Colors.white),
                                        ),
                                      ),
                                      Padding(
                                        padding: EdgeInsets.symmetric(horizontal: 4.w),
                                        child: Text(
                                          '$qty',
                                          style: TextStyle(
                                            fontSize: 11.5.sp,
                                            fontWeight: FontWeight.w900,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                      GestureDetector(
                                        onTap: () => _updateQuantity(item, 1),
                                        child: Padding(
                                          padding: EdgeInsets.all(2.r),
                                          child: Icon(LucideIcons.plus, size: 12.sp, color: Colors.white),
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                GestureDetector(
                                  onTap: () => _updateQuantity(item, 1),
                                  child: Container(
                                    padding: EdgeInsets.all(6.r),
                                    decoration: BoxDecoration(
                                      color: Colors.grey.shade100,
                                      borderRadius: BorderRadius.circular(8.r),
                                    ),
                                    child: Icon(LucideIcons.plus, size: 13.sp, color: Colors.grey.shade700),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                ),
    );
  }

  Widget _buildWideOrderPanel(BoxConstraints constraints) {
    final panelWidth = (constraints.maxWidth * 0.38).clamp(280.0, 360.0);
    return Container(
      width: panelWidth,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(left: BorderSide(color: Colors.grey.shade200)),
      ),
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_totalItemQuantity()} items',
                      style: TextStyle(
                        fontSize: 14.sp,
                        fontWeight: FontWeight.w900,
                        color: Colors.black,
                        height: 1.1,
                      ),
                    ),
                    Text(
                      'Order Summary',
                      style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'TOTAL',
                      style: TextStyle(
                        fontSize: 9.sp,
                        fontWeight: FontWeight.w900,
                        color: Colors.grey,
                        letterSpacing: 1,
                        height: 1.1,
                      ),
                    ),
                    Text(
                      '₹${_totalPrice()}',
                      style: TextStyle(
                        fontSize: 20.sp,
                        fontWeight: FontWeight.w900,
                        color: Colors.black,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, color: Colors.grey.shade100, thickness: 1),
          Expanded(
            child: (_cart.isEmpty && _existingItems.isEmpty)
                ? Center(
                    child: Padding(
                      padding: EdgeInsets.all(24.r),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.shoppingBag, size: 40.sp, color: Colors.grey.shade300),
                          SizedBox(height: 12.h),
                          Text(
                            'Your cart is empty',
                            style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.bold, color: Colors.grey.shade500),
                          ),
                          SizedBox(height: 4.h),
                          Text(
                            'Tap items on the left to add them to this order',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 11.sp, color: Colors.grey.shade400),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView(
                    padding: EdgeInsets.zero,
                    physics: const BouncingScrollPhysics(),
                    children: [
                      ..._existingItems.values.map((line) => _buildCartLine(line, true)),
                      ..._cart.values.map((item) => _buildCartLine(item, false)),
                    ],
                  ),
          ),
          Container(
            padding: EdgeInsets.all(16.w),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Colors.grey.shade100)),
            ),
            child: widget.onCartConfirmed != null
                ? SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: _cart.isEmpty ? null : () => _handleSendOrder(shouldPrintKOT: false),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green,
                        foregroundColor: Colors.white,
                        padding: EdgeInsets.symmetric(vertical: 14.h),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
                      ),
                      child: Text(
                        _confirmButtonLabel(withPrint: false),
                        style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900, letterSpacing: 1),
                      ),
                    ),
                  )
                : _buildPlaceOrderBtn(),
          ),
        ],
      ),
    );
  }

  Widget _buildQRModal() {
    return Container(
      color: Colors.black87,
      alignment: Alignment.center,
      child: Container(
        margin: EdgeInsets.all(32.r),
        padding: EdgeInsets.all(24.r),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24.r)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("Scan & Pay", style: TextStyle(fontSize: 20.sp, fontWeight: FontWeight.bold)),
            SizedBox(height: 16.h),
            if (_qrData!['qrImageUrl'] != null)
              Image.network(_qrData!['qrImageUrl'], height: 200.h, width: 200.w),
            SizedBox(height: 12.h),
            Text("UPI ID: ${_qrData!['upiId']}", style: const TextStyle(fontWeight: FontWeight.bold)),
            SizedBox(height: 24.h),
            ElevatedButton(
              onPressed: _resetAndClose,
              style: ElevatedButton.styleFrom(backgroundColor: Colors.green, padding: EdgeInsets.symmetric(horizontal: 32.w, vertical: 12.h)),
              child: const Text("Done", style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  /// Food truck: after placing the order, collect payment right away.
  Widget _buildPostOrderModal() {
    final orderId = (_createdOrderRef!['_id'] ?? '').toString();
    final shortId = orderId.length > 4 ? orderId.substring(orderId.length - 4) : orderId;
    final name = orTextFallback(_createdOrderRef!['customerName'], 'Guest');

    Widget payButton(String label, String method, Color color, IconData icon) {
      return Expanded(
        child: ElevatedButton.icon(
          onPressed: _paymentProcessing ? null : () => _handlePostOrderPayment(method),
          icon: Icon(icon, size: 16.sp),
          label: Text(label, style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900, letterSpacing: 0.5)),
          style: ElevatedButton.styleFrom(
            backgroundColor: color,
            foregroundColor: Colors.white,
            padding: EdgeInsets.symmetric(vertical: 14.h),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
          ),
        ),
      );
    }

    return Container(
      color: Colors.black87,
      alignment: Alignment.center,
      child: Container(
        width: 420,
        margin: EdgeInsets.all(24.r),
        padding: EdgeInsets.all(24.r),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(24.r)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("ORDER PLACED", style: TextStyle(fontSize: 18.sp, fontWeight: FontWeight.w900, color: Colors.black)),
            SizedBox(height: 6.h),
            Text(
              "#${shortId.toUpperCase()} · $name",
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w800, color: Colors.grey.shade600),
            ),
            SizedBox(height: 16.h),
            Text("₹${_newItemsTotal()}", style: TextStyle(fontSize: 28.sp, fontWeight: FontWeight.w900, color: Colors.black)),
            SizedBox(height: 20.h),
            Row(
              children: [
                payButton("CASH", "CASH", Colors.green, LucideIcons.banknote),
                SizedBox(width: 8.w),
                payButton("UPI", "UPI", Colors.blue, LucideIcons.smartphone),
                SizedBox(width: 8.w),
                payButton("CARD", "CARD", Colors.deepPurple, LucideIcons.creditCard),
              ],
            ),
            SizedBox(height: 10.h),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: _paymentProcessing ? null : () => _handlePostOrderPayment('PAY_LATER'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.orange.shade800,
                  side: BorderSide(color: Colors.orange.shade200, width: 2),
                  padding: EdgeInsets.symmetric(vertical: 12.h),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
                ),
                child: Text("PAY LATER", style: TextStyle(fontSize: 11.sp, fontWeight: FontWeight.w900, letterSpacing: 0.5)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryPill(String id, String name) {
    final isSelected = _selectedCategory == id;
    return GestureDetector(
      onTap: () {
        setState(() {
          _selectedCategory = id;
          _searchQuery = "";
          _searchController.clear();
        });
      },
      child: Container(
        margin: EdgeInsets.only(right: 8.w),
        padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
        decoration: BoxDecoration(
          color: isSelected ? Colors.black87 : Colors.grey.shade100,
          borderRadius: BorderRadius.circular(30.r),
        ),
        child: Text(
          name.toUpperCase(),
          style: TextStyle(
            fontSize: 10.sp,
            fontWeight: FontWeight.w900,
            color: isSelected ? Colors.white : Colors.grey.shade500,
            letterSpacing: 0.5,
          ),
        ),
      ),
    );
  }

  Widget _buildBottomSheet() {
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      bottom: _mobileSheetExpanded ? 0 : -(MediaQuery.of(context).size.height * 0.78 - 140.h),
      left: 0,
      right: 0,
      height: MediaQuery.of(context).size.height * 0.78,
      child: GestureDetector(
        onVerticalDragUpdate: (details) {
          if (details.primaryDelta! > 10) {
            setState(() => _mobileSheetExpanded = false);
          } else if (details.primaryDelta! < -10) {
            setState(() => _mobileSheetExpanded = true);
          }
        },
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(22.r)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.14),
                blurRadius: 32.r,
                offset: Offset(0, -6.h),
              ),
            ],
          ),
          child: Column(
            children: [
              GestureDetector(
                onTap: () => setState(() => _mobileSheetExpanded = !_mobileSheetExpanded),
                child: Container(
                  color: Colors.transparent,
                  child: Column(
                    children: [
                      Padding(
                        padding: EdgeInsets.only(top: 10.h, bottom: 6.h),
                        child: Container(
                          width: 36.w,
                          height: 3.h,
                          decoration: BoxDecoration(
                            color: Colors.grey.shade200,
                            borderRadius: BorderRadius.circular(10.r),
                          ),
                        ),
                      ),
                      Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 8.h),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${_totalItemQuantity()} items',
                                  style: TextStyle(
                                    fontSize: 14.sp,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.black,
                                    height: 1.1,
                                  ),
                                ),
                                Text(
                                  _mobileSheetExpanded ? 'tap to collapse' : 'tap to view order',
                                  style: TextStyle(
                                    fontSize: 10.sp,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.grey,
                                    height: 1.1,
                                  ),
                                ),
                              ],
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  'TOTAL',
                                  style: TextStyle(
                                    fontSize: 9.sp,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.grey,
                                    letterSpacing: 1,
                                    height: 1.1,
                                  ),
                                ),
                                Text(
                                  '₹${_totalPrice()}',
                                  style: TextStyle(
                                    fontSize: 20.sp,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.black,
                                    height: 1.1,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (!_mobileSheetExpanded)
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 16.w).copyWith(bottom: 16.h),
                          child: _buildPlaceOrderBtn(),
                        ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: Colors.grey.shade100, thickness: 1),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.zero,
                  physics: const BouncingScrollPhysics(),
                  children: [
                    ..._existingItems.values.map((line) => _buildCartLine(line, true)),
                    ..._cart.values.map((item) => _buildCartLine(item, false)),
                  ],
                ),
              ),
              Container(
                padding: EdgeInsets.all(16.w),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border(top: BorderSide(color: Colors.grey.shade100)),
                ),
                child: _buildPlaceOrderBtn(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCartLine(dynamic itemRaw, bool isExisting) {
    final Map<String, dynamic> item = itemRaw is Map
        ? Map<String, dynamic>.from(itemRaw)
        : <String, dynamic>{};
    final String itemId = (item['_id'] ?? '').toString();
    final String note = isExisting
        ? (item['note'] ?? item['notes'] ?? item['instruction'] ?? '').toString()
        : (_notesByItemId[itemId] ??
            (_noteControllers[itemId]?.text.trim().isNotEmpty == true
                ? _noteControllers[itemId]!.text.trim()
                : (_cart[itemId]?['note'] ?? '').toString()));

    return Container(
      padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
      color: isExisting ? Colors.transparent : Colors.green.shade50.withValues(alpha: 0.3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!isExisting)
                      Container(
                        margin: EdgeInsets.only(bottom: 4.h),
                        padding: EdgeInsets.symmetric(horizontal: 6.w, vertical: 2.h),
                        decoration: BoxDecoration(
                          color: Colors.green.shade100,
                          borderRadius: BorderRadius.circular(4.r),
                        ),
                        child: Text(
                          'NEW',
                          style: TextStyle(
                            fontSize: 8.sp,
                            fontWeight: FontWeight.w900,
                            color: Colors.green.shade700,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                    Text(
                      (item['name'] ?? '').toString().toUpperCase(),
                      style: TextStyle(
                        fontSize: 12.sp,
                        fontWeight: FontWeight.w900,
                        color: Colors.black87,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    SizedBox(height: 2.h),
                    Text(
                      '₹${item['basePrice']} each',
                      style: TextStyle(
                        fontSize: 10.sp,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey.shade600,
                      ),
                    ),
                    if (isExisting) ...[
                      Builder(builder: (context) {
                        final timeStr = _formatTime(item['addedAt'] ?? item['createdAt']);
                        if (timeStr.isEmpty) return const SizedBox.shrink();
                        return Padding(
                          padding: EdgeInsets.only(top: 2.h),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.clock,
                                size: 10.sp,
                                color: const Color(0xFF94A3B8),
                              ),
                              SizedBox(width: 4.w),
                              Text(
                                timeStr,
                                style: TextStyle(
                                  fontSize: 10.sp,
                                  fontWeight: FontWeight.w600,
                                  color: const Color(0xFF64748B),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ),
              SizedBox(width: 10.w),
              Row(
                children: [
                  Container(
                    decoration: BoxDecoration(
                      color: isExisting ? Colors.grey.shade100 : const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8.r),
                    ),
                    padding: EdgeInsets.all(4.r),
                    child: Row(
                      children: [
                        GestureDetector(
                          onTap: () => isExisting
                              ? _updateExistingQuantity(item['_id'], -1)
                              : _updateQuantity(item, -1),
                          child: Padding(
                            padding: EdgeInsets.all(4.r),
                            child: Icon(
                              LucideIcons.minus,
                              size: 13.sp,
                              color: isExisting ? Colors.grey.shade600 : Colors.white,
                            ),
                          ),
                        ),
                        SizedBox(width: 4.w),
                        Text(
                          '${item['quantity']}',
                          style: TextStyle(
                            fontSize: 13.sp,
                            fontWeight: FontWeight.w900,
                            color: isExisting ? Colors.black87 : Colors.white,
                          ),
                        ),
                        SizedBox(width: 4.w),
                        GestureDetector(
                          onTap: () => isExisting
                              ? _updateExistingQuantity(item['_id'], 1)
                              : _updateQuantity(item, 1),
                          child: Padding(
                            padding: EdgeInsets.all(4.r),
                            child: Icon(
                              LucideIcons.plus,
                              size: 13.sp,
                              color: isExisting ? Colors.grey.shade600 : Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isExisting) ...[
                    SizedBox(width: 6.w),
                    GestureDetector(
                      onTap: () => _removeExistingLine(item['_id']),
                      child: Padding(
                        padding: EdgeInsets.all(4.r),
                        child: Icon(
                          LucideIcons.trash2,
                          size: 14.sp,
                          color: Colors.grey.shade400,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),

          // Note Section:
          if (isExisting && note.trim().isNotEmpty) ...[
            Container(
              margin: EdgeInsets.only(top: 8.h),
              padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED), // orange-50
                borderRadius: BorderRadius.circular(20.r),
                border: Border.all(color: const Color(0xFFFED7AA)), // orange-200
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('📝 ', style: TextStyle(fontSize: 10.sp)),
                  Flexible(
                    child: Text(
                      note,
                      style: TextStyle(
                        fontSize: 10.5.sp,
                        fontWeight: FontWeight.w800,
                        color: const Color(0xFFC2410C), // orange-700
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ] else if (!isExisting) ...[
            Container(
              margin: EdgeInsets.only(top: 8.h),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10.r),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: TextField(
                controller: _getNoteController(itemId, note),
                style: TextStyle(
                  fontSize: 11.sp,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFF334155),
                ),
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
                  hintText: 'Note (jaise: no onion, extra spicy)',
                  hintStyle: TextStyle(
                    fontSize: 10.5.sp,
                    color: const Color(0xFF94A3B8),
                    fontWeight: FontWeight.w500,
                  ),
                  border: InputBorder.none,
                ),
                onChanged: (val) {
                  final trimmed = val.trim();
                  _notesByItemId[itemId] = trimmed;
                  if (_cart.containsKey(itemId)) {
                    _cart[itemId]['note'] = trimmed;
                    _cart[itemId]['notes'] = trimmed;
                    _cart[itemId]['instruction'] = trimmed;
                  }
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPlaceOrderBtn() {
    final bool disabled = _isSubmitDisabled();
    final bool canPrint = _canPrintKOT;

    // When KOT printing is enabled: show two buttons (matches JS canPrintKOT flow)
    if (canPrint) {
      return Column(
        children: [
          // Primary: Place Order + KOT
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: disabled
                  ? null
                  : () {
                      setState(() => _mobileSheetExpanded = false);
                      _handleSendOrder(shouldPrintKOT: true);
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: disabled ? Colors.grey.shade300 : Colors.deepOrange,
                foregroundColor: Colors.white,
                elevation: disabled ? 0 : 8,
                shadowColor: Colors.deepOrange.withValues(alpha: 0.4),
                padding: EdgeInsets.symmetric(vertical: 14.h),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12.r),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(LucideIcons.printer, size: 14.sp),
                  SizedBox(width: 6.w),
                  Text(
                    _confirmButtonLabel(withPrint: true),
                    style: TextStyle(
                      fontSize: 12.sp,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(height: 8.h),
          // Secondary: Save/Place without KOT
          SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: disabled
                  ? null
                  : () {
                      setState(() => _mobileSheetExpanded = false);
                      _handleSendOrder(shouldPrintKOT: false);
                    },
              style: OutlinedButton.styleFrom(
                foregroundColor: disabled ? Colors.grey.shade300 : const Color(0xFF64748B),
                side: BorderSide(
                  color: disabled ? Colors.grey.shade200 : const Color(0xFFCBD5E1),
                  width: 2,
                ),
                padding: EdgeInsets.symmetric(vertical: 10.h),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12.r),
                ),
              ),
              child: Text(
                _confirmButtonLabel(withPrint: false),
                style: TextStyle(
                  fontSize: 11.sp,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1,
                ),
              ),
            ),
          ),
        ],
      );
    }

    // No KOT enabled: single button
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton(
        onPressed: disabled
            ? null
            : () {
                setState(() => _mobileSheetExpanded = false);
                _handleSendOrder(shouldPrintKOT: false);
              },
        style: ElevatedButton.styleFrom(
          backgroundColor: disabled ? Colors.grey.shade300 : Colors.deepOrange,
          foregroundColor: Colors.white,
          elevation: disabled ? 0 : 8,
          shadowColor: Colors.deepOrange.withValues(alpha: 0.4),
          padding: EdgeInsets.symmetric(vertical: 14.h),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12.r),
          ),
        ),
        child: Text(
          _confirmButtonLabel(withPrint: false),
          style: TextStyle(
            fontSize: 12.sp,
            fontWeight: FontWeight.w900,
            letterSpacing: 1,
          ),
        ),
      ),
    );
  }
}

