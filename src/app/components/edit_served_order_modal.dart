// EDIT A SERVED & PAID ORDER — port of the website's
// components/EditServedOrderModal.jsx (owner / Full access manager + own
// password). Change item quantities and/or the payment mode; the server
// recalculates the bill (GST, discount) and saves who edited (order.editLog).
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../utils/apiClient.dart';
import '../../utils/order_edit_auth.dart';

const List<String> _methods = ['CASH', 'UPI', 'CARD'];

String _money(dynamic v) {
  final n = v is num ? v : num.tryParse('$v') ?? 0;
  return n == n.roundToDouble() ? n.round().toString() : n.toStringAsFixed(2);
}

/// Shows the editor; resolves to the updated order (to merge into lists) or
/// `null` when nothing was saved.
Future<Map<String, dynamic>?> showEditServedOrderModal(
  BuildContext context,
  Map order,
) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _EditServedOrderDialog(order: order),
  );
}

class _EditServedOrderDialog extends StatefulWidget {
  final Map order;
  const _EditServedOrderDialog({required this.order});

  @override
  State<_EditServedOrderDialog> createState() => _EditServedOrderDialogState();
}

class _EditServedOrderDialogState extends State<_EditServedOrderDialog> {
  late final List<Map> _lines;
  late final Map<String, int> _qty;
  late String _method;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _lines = ((widget.order['items'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    _qty = {for (final i in _lines) _id(i): _origQty(i)};
    final pm = '${widget.order['paymentMethod'] ?? ''}';
    _method = _methods.contains(pm) ? pm : 'CASH';
  }

  String _id(Map i) => '${i['_id'] ?? ''}';
  int _origQty(Map i) => (i['quantity'] is num)
      ? (i['quantity'] as num).toInt()
      : int.tryParse('${i['quantity']}') ?? 0;
  num _price(Map i) =>
      i['basePrice'] is num ? i['basePrice'] : num.tryParse('${i['basePrice']}') ?? 0;
  int _q(Map i) => _qty[_id(i)] ?? _origQty(i);
  String _name(Map i) {
    final item = i['item'];
    final n = item is Map ? item['branchName'] : null;
    return '${n ?? i['name'] ?? 'Item'}';
  }

  List<Map> get _changed => _lines.where((i) => _q(i) != _origQty(i)).toList();
  bool get _methodChanged => _method != '${widget.order['paymentMethod'] ?? ''}';
  num get _itemsChange =>
      _lines.fold<num>(0, (s, i) => s + (_q(i) - _origQty(i)) * _price(i));

  void _step(Map i, int d) =>
      setState(() => _qty[_id(i)] = (_q(i) + d).clamp(0, 999));

  void _toast(String msg, {bool error = false, int seconds = 3}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
      duration: Duration(seconds: seconds),
    ));
  }

  Future<void> _save() async {
    final changed = _changed;
    if (changed.isEmpty && !_methodChanged) {
      _toast('No changes to save', error: true);
      return;
    }
    if (!_lines.any((i) => _q(i) > 0)) {
      _toast('At least one item must stay. To remove the whole order, delete it.',
          error: true);
      return;
    }
    final editPassword = await getEditPassword(
      context,
      message: 'Editing a served & paid order needs your own login password. '
          'Your name is saved on the order.',
    );
    if (editPassword == null || !mounted) return;
    setState(() => _saving = true);
    try {
      final r = await apiFetch(
        '/api/admin/orders/${widget.order['_id']}/edit-served',
        method: 'PATCH',
        data: {
          'items': [
            for (final i in changed) {'lineId': _id(i), 'quantity': _q(i)},
          ],
          if (_methodChanged) 'paymentMethod': _method,
          'editPassword': editPassword,
        },
      );
      final res = r is Map ? r : const {};
      final diff = res['difference'] is num
          ? res['difference'] as num
          : num.tryParse('${res['difference']}') ?? 0;
      final newAmount = _money(res['newAmount']);
      if (!mounted) return;
      _toast(
        diff < 0
            ? 'Saved. New bill ₹$newAmount — give back ₹${_money(diff.abs())} to the customer'
            : diff > 0
                ? 'Saved. New bill ₹$newAmount — collect ₹${_money(diff)} more'
                : 'Order updated',
        seconds: 6,
      );
      final updated = res['order'];
      Navigator.of(context).pop(
          updated is Map ? Map<String, dynamic>.from(updated) : null);
    } catch (e) {
      if (isEditPasswordError(e)) forgetEditPassword();
      final msg = e is ApiException
          ? e.message
          : '$e'.replaceFirst('Exception: ', '');
      if (mounted) {
        _toast(msg.isEmpty ? 'Could not edit order' : msg, error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final o = widget.order;
    final table = '${o['tableNumber'] ?? ''}';
    final who = table.isNotEmpty && table != 'null'
        ? 'Table $table'
        : ('${o['customerName'] ?? ''}'.isNotEmpty ? '${o['customerName']}' : 'Order');
    final paid = _money(o['finalAmount'] ?? o['estimatedTotal']);
    final changed = _changed;
    final itemsChange = _itemsChange;

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 448,
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 16),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Color(0xFFF1F5F9))),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: const [
                          Icon(LucideIcons.pencil, size: 18, color: Color(0xFFEA580C)),
                          SizedBox(width: 8),
                          Text('Edit served order',
                              style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF0F172A))),
                        ]),
                        const SizedBox(height: 2),
                        Text(
                          '$who · Paid ₹$paid via ${o['paymentMethod'] ?? '-'}',
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF64748B)),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: _saving ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(LucideIcons.x, size: 20, color: Color(0xFF64748B)),
                    tooltip: 'Close',
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // item lines
                    Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        children: [
                          for (var k = 0; k < _lines.length; k++) ...[
                            if (k > 0)
                              const Divider(height: 1, color: Color(0xFFF1F5F9)),
                            _lineRow(_lines[k]),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    const Text('PAYMENT MODE',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 2,
                            color: Color(0xFF64748B))),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        for (var k = 0; k < _methods.length; k++) ...[
                          if (k > 0) const SizedBox(width: 8),
                          Expanded(child: _methodButton(_methods[k])),
                        ],
                      ],
                    ),
                    if (changed.isNotEmpty || _methodChanged) ...[
                      const SizedBox(height: 20),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFBEB),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: DefaultTextStyle(
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF92400E)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (changed.isNotEmpty)
                                Text(
                                    'Items ${itemsChange < 0 ? '−' : '+'}₹${_money(itemsChange.abs())} '
                                    '(GST & discount are recalculated on save)'),
                              if (_methodChanged)
                                Text('Payment mode: ${o['paymentMethod']} → $_method'),
                              const SizedBox(height: 4),
                              const Text(
                                'Your password is asked on save. Your name is saved on the order.',
                                style: TextStyle(color: Color(0xFFB45309)),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton(
                          onPressed: _saving ? null : () => Navigator.of(context).pop(),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                            side: const BorderSide(color: Color(0xFFE2E8F0)),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          child: const Text('Cancel',
                              style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF334155))),
                        ),
                        const SizedBox(width: 12),
                        ElevatedButton(
                          onPressed: _saving ? null : _save,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFEA580C),
                            disabledBackgroundColor:
                                const Color(0xFFEA580C).withValues(alpha: 0.5),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          child: Text(_saving ? 'Saving...' : 'Save changes',
                              style: const TextStyle(fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _lineRow(Map i) {
    final q = _q(i);
    final orig = _origQty(i);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _name(i).toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                    color: q == 0 ? const Color(0xFFCBD5E1) : const Color(0xFF1E293B),
                    decoration: q == 0 ? TextDecoration.lineThrough : null,
                  ),
                ),
                Text(
                  '₹${_money(_price(i))} each${q != orig ? ' · was $orig' : ''}',
                  style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF94A3B8)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _stepBtn(LucideIcons.minus, () => _step(i, -1)),
                SizedBox(
                  width: 24,
                  child: Text('$q',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF1E293B))),
                ),
                _stepBtn(LucideIcons.plus, () => _step(i, 1)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _stepBtn(IconData icon, VoidCallback onTap) => InkWell(
        onTap: _saving ? null : onTap,
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(icon, size: 13, color: const Color(0xFF64748B)),
        ),
      );

  Widget _methodButton(String m) {
    final active = _method == m;
    return InkWell(
      onTap: _saving ? null : () => setState(() => _method = m),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? const Color(0xFF0F172A) : const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(m,
            style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w900,
                color: active ? Colors.white : const Color(0xFF334155))),
      ),
    );
  }
}
