// Kitchen ON/OFF switch, Night-menu strip and "copy to Day/Night menu"
// dialog — ports of the website Menu Manager / Table Management
// (dashboard/menu/page.js + OwnerSetup/page.jsx, Oct–Dec 2026).
//
// Backend (order.controller.js):
//   GET   /api/orders/kitchen-status?restaurantId=  → {open, message}
//   PATCH /api/orders/kitchen-status {open, message} → emits kitchen_status_changed
//   GET   /api/orders/night-menu?restaurantId=     → {active, mode, manualOn, autoStart, autoEnd}
//   PATCH /api/orders/night-menu {mode|manualOn|autoStart|autoEnd} → emits night_menu_changed
import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/live_socket.dart';
import '../../utils/apiClient.dart';

void _snack(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(msg), backgroundColor: error ? Colors.red : null),
  );
}

String _err(Object e) =>
    e is ApiException ? e.message : '$e'.replaceFirst('Exception: ', '');

/// Website `prompt(...)` for the message customers see while the kitchen is
/// closed. `null` = cancelled.
Future<String?> askKitchenClosedMessage(BuildContext context, String defaultMsg) {
  final ctrl = TextEditingController(text: defaultMsg);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Turn kitchen OFF?',
          style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Customer ko kya message dikhana hai?\n(khali chhodo to default message dikhega)',
            style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: ctrl,
            maxLength: 200,
            maxLines: 2,
            decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFEF4444)),
          onPressed: () => Navigator.pop(ctx, ctrl.text),
          child: const Text('Turn OFF'),
        ),
      ],
    ),
  ).whenComplete(ctrl.dispose);
}

// ─────────────────────────────────────────────────────────────────────────────
// KITCHEN ON/OFF
// ─────────────────────────────────────────────────────────────────────────────

/// Loads + toggles the kitchen switch and stays in sync with
/// `kitchen_status_changed` from other devices.
mixin KitchenStatusMixin<T extends StatefulWidget> on State<T> {
  bool kitchenOpen = true;
  bool kitchenSaving = false;
  StreamSubscription<LiveEvent>? _kitchenSub;

  String? get kitchenRestaurantId;

  /// Default text offered when turning the kitchen off.
  String get kitchenDefaultClosedMessage;

  void initKitchenStatus() {
    _loadKitchen();
    _kitchenSub = LiveEvents.on({'kitchen_status_changed'}).listen((e) {
      final d = e.data;
      if (d is Map && mounted) setState(() => kitchenOpen = d['open'] != false);
    });
  }

  void disposeKitchenStatus() => _kitchenSub?.cancel();

  Future<void> _loadKitchen() async {
    final id = kitchenRestaurantId;
    if (id == null || id.isEmpty) return;
    try {
      final d = await apiFetch('/api/orders/kitchen-status?restaurantId=$id');
      if (d is Map && mounted) setState(() => kitchenOpen = d['open'] != false);
    } catch (_) {}
  }

  Future<void> toggleKitchen({
    String onMsg = 'Kitchen ON',
    String offMsg = "Kitchen OFF: customers can't order",
  }) async {
    final next = !kitchenOpen;
    String message = '';
    if (!next) {
      final input = await askKitchenClosedMessage(context, kitchenDefaultClosedMessage);
      if (input == null) return; // cancel
      message = input;
    }
    if (!mounted) return;
    setState(() => kitchenSaving = true);
    try {
      final d = await apiFetch('/api/orders/kitchen-status',
          method: 'PATCH', data: {'open': next, 'message': message});
      final open = d is Map ? d['open'] != false : next;
      if (!mounted) return;
      setState(() => kitchenOpen = open);
      _snack(context, open ? onMsg : offMsg);
    } catch (e) {
      if (mounted) _snack(context, _err(e).isEmpty ? 'Failed' : _err(e), error: true);
    } finally {
      if (mounted) setState(() => kitchenSaving = false);
    }
  }
}

/// Website Menu Manager "Kitchen ON/OFF strip".
class KitchenStrip extends StatelessWidget {
  final bool open;
  final bool saving;
  final VoidCallback onToggle;
  const KitchenStrip({super.key, required this.open, required this.saving, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: open ? const Color(0x99ECFDF5) : const Color(0xFFFEF2F2),
        border: Border(
          bottom: BorderSide(color: open ? const Color(0xFFD1FAE5) : const Color(0xFFFEE2E2)),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: open ? const Color(0xFF10B981) : const Color(0xFFEF4444),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'KITCHEN ${open ? 'ON' : 'OFF'}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1,
                    color: open ? const Color(0xFF047857) : const Color(0xFFDC2626),
                  ),
                ),
                Text(
                  open ? 'Customers can order from QR' : 'Customers can only view the menu',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _StripButton(
            label: saving ? '...' : (open ? 'TURN OFF' : 'TURN ON'),
            color: open ? const Color(0xFFEF4444) : const Color(0xFF10B981),
            onTap: saving ? null : onToggle,
          ),
        ],
      ),
    );
  }
}

/// Compact Kitchen ON/OFF pill (Table Management header).
class KitchenPill extends StatelessWidget {
  final bool open;
  final bool saving;
  final VoidCallback onToggle;
  const KitchenPill({super.key, required this.open, required this.saving, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: saving ? 0.6 : 1,
      child: InkWell(
        onTap: saving ? null : onToggle,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: open ? const Color(0xFFECFDF5) : const Color(0xFFFEF2F2),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: open ? const Color(0xFFA7F3D0) : const Color(0xFFFECACA)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: open ? const Color(0xFF10B981) : const Color(0xFFEF4444),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                open ? 'KITCHEN ON' : 'KITCHEN OFF',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.2,
                  color: open ? const Color(0xFF047857) : const Color(0xFFDC2626),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StripButton extends StatelessWidget {
  final String label;
  final Color color;
  final VoidCallback? onTap;
  const _StripButton({required this.label, required this.color, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.6 : 1,
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// NIGHT MENU
// ─────────────────────────────────────────────────────────────────────────────

class NightMenuState {
  final bool active;
  final String mode; // OFF | MANUAL | AUTO
  final bool manualOn;
  final String autoStart;
  final String autoEnd;
  const NightMenuState({
    this.active = false,
    this.mode = 'OFF',
    this.manualOn = false,
    this.autoStart = '23:59',
    this.autoEnd = '06:00',
  });

  factory NightMenuState.fromJson(dynamic d) {
    if (d is! Map) return const NightMenuState();
    return NightMenuState(
      active: d['active'] == true,
      mode: '${d['mode'] ?? 'OFF'}',
      manualOn: d['manualOn'] == true,
      autoStart: '${d['autoStart'] ?? '23:59'}',
      autoEnd: '${d['autoEnd'] ?? '06:00'}',
    );
  }
}

/// Self-contained website "🌙 Night menu strip".
class NightMenuStrip extends StatefulWidget {
  final String? restaurantId;
  const NightMenuStrip({super.key, required this.restaurantId});

  @override
  State<NightMenuStrip> createState() => _NightMenuStripState();
}

class _NightMenuStripState extends State<NightMenuStrip> {
  NightMenuState _night = const NightMenuState();
  bool _saving = false;
  String _start = '23:59';
  String _end = '06:00';
  StreamSubscription<LiveEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = LiveEvents.on({'night_menu_changed'}).listen((e) {
      if (!mounted) return;
      final n = NightMenuState.fromJson(e.data);
      setState(() {
        _night = n;
        _start = n.autoStart;
        _end = n.autoEnd;
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final id = widget.restaurantId;
    if (id == null || id.isEmpty) return;
    try {
      final d = await apiFetch('/api/orders/night-menu?restaurantId=$id');
      if (!mounted) return;
      final n = NightMenuState.fromJson(d);
      setState(() {
        _night = n;
        _start = n.autoStart;
        _end = n.autoEnd;
      });
    } catch (_) {}
  }

  Future<void> _save(Map<String, dynamic> patch) async {
    setState(() => _saving = true);
    try {
      final d = await apiFetch('/api/orders/night-menu', method: 'PATCH', data: patch);
      if (!mounted) return;
      final n = NightMenuState.fromJson(d);
      setState(() {
        _night = n;
        _start = n.autoStart;
        _end = n.autoEnd;
      });
      _snack(context, 'Night menu updated');
    } catch (e) {
      if (mounted) {
        final m = _err(e);
        _snack(context, m.isEmpty ? 'Failed to update night menu' : m, error: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickTime(bool start) async {
    final cur = start ? _start : _end;
    final parts = cur.split(':');
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(
        hour: int.tryParse(parts.first) ?? 0,
        minute: int.tryParse(parts.length > 1 ? parts[1] : '0') ?? 0,
      ),
    );
    if (picked == null || !mounted) return;
    final v = '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() => start ? _start = v : _end = v);
  }

  Widget _modeButton(String m) {
    final selected = _night.mode == m;
    return Padding(
      padding: const EdgeInsets.only(right: 8, bottom: 6),
      child: Opacity(
        opacity: _saving ? 0.6 : 1,
        child: InkWell(
          onTap: _saving || selected ? null : () => _save({'mode': m}),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFF0F172A) : Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? const Color(0xFF0F172A) : const Color(0xFFE2E8F0)),
            ),
            child: Text(
              m == 'OFF' ? 'OFF' : m == 'MANUAL' ? 'MANUAL' : 'AUTOMATIC',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2,
                color: selected ? Colors.white : const Color(0xFF64748B),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _timeChip(String label, String value, bool start) {
    return Padding(
      padding: const EdgeInsets.only(right: 8, bottom: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: Color(0xFF94A3B8))),
          const SizedBox(width: 6),
          InkWell(
            onTap: () => _pickTime(start),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final n = _night;
    final timesChanged = _start != n.autoStart || _end != n.autoEnd;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: n.active ? const Color(0xFFEEF2FF) : const Color(0xB3F8FAFC),
        border: Border(
          bottom: BorderSide(color: n.active ? const Color(0xFFE0E7FF) : const Color(0xFFF1F5F9)),
        ),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(n.active ? '🌙' : '☀️', style: const TextStyle(fontSize: 18)),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      n.active ? 'NIGHT MENU IS LIVE' : 'DAY MENU IS LIVE',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1,
                        color: n.active ? const Color(0xFF4338CA) : const Color(0xFF475569),
                      ),
                    ),
                    Text(
                      n.mode == 'MANUAL'
                          ? 'Manual: you switch it ON / OFF yourself.'
                          : n.mode == 'AUTO'
                              ? 'Automatic: night menu from ${n.autoStart} to ${n.autoEnd}'
                              : 'Night menu is OFF. Customers always see the day menu.',
                      style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w500, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final m in const ['OFF', 'MANUAL', 'AUTO']) _modeButton(m),
              if (n.mode == 'MANUAL')
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _StripButton(
                    label: n.manualOn ? 'TURN NIGHT OFF' : 'TURN NIGHT ON',
                    color: n.manualOn ? const Color(0xFFEF4444) : const Color(0xFF4F46E5),
                    onTap: _saving ? null : () => _save({'manualOn': !n.manualOn}),
                  ),
                ),
              if (n.mode == 'AUTO') ...[
                _timeChip('FROM', _start, true),
                _timeChip('TO', _end, false),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _StripButton(
                    label: 'SAVE TIMES',
                    color: const Color(0xFF4F46E5),
                    onTap: _saving || !timesChanged
                        ? null
                        : () => _save({'autoStart': _start, 'autoEnd': _end}),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// DAY / NIGHT tab chips with item counts (website menu header).
class MenuTypeTabs extends StatelessWidget {
  final String value; // DAY | NIGHT
  final int dayCount;
  final int nightCount;
  final ValueChanged<String> onChanged;
  const MenuTypeTabs({
    super.key,
    required this.value,
    required this.dayCount,
    required this.nightCount,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    Widget chip(String key, String label, int count) {
      final sel = value == key;
      final selColor = key == 'NIGHT' ? const Color(0xFF4F46E5) : const Color(0xFF0F172A);
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: InkWell(
          onTap: () => onChanged(key),
          borderRadius: BorderRadius.circular(999),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: sel ? selColor : Colors.white,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: sel ? selColor : const Color(0xFFE2E8F0)),
            ),
            child: Text(
              '$label  $count',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2,
                color: sel ? Colors.white : const Color(0xFF64748B),
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        chip('DAY', '☀️ DAY MENU', dayCount),
        chip('NIGHT', '🌙 NIGHT MENU', nightCount),
      ],
    );
  }
}

/// "NIGHT" for night items, "DAY" for everything else (website rule).
String menuTypeOf(dynamic item) =>
    (item is Map && item['menuType'] == 'NIGHT') ? 'NIGHT' : 'DAY';

/// Website copy modal: choose the category for the copy. Returns the
/// category id, or null when cancelled.
Future<String?> showCopyToMenuDialog(
  BuildContext context, {
  required Map item,
  required String to,
  required List<dynamic> categories,
  required String initialCategoryId,
}) {
  String selected = initialCategoryId;
  final ids = categories.whereType<Map>().map((c) => '${c['_id']}').toSet();
  if (!ids.contains(selected)) selected = '';
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              to == 'NIGHT' ? '🌙 COPY TO NIGHT MENU' : '☀️ COPY TO DAY MENU',
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2,
                color: Color(0xFF94A3B8),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '${item['name'] ?? ''}'.toUpperCase(),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Color(0xFF0F172A)),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'PUT IT IN WHICH CATEGORY?',
              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w900, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              initialValue: selected.isEmpty ? null : selected,
              isExpanded: true,
              hint: const Text('Select category…'),
              decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
              items: [
                for (final c in categories.whereType<Map>())
                  DropdownMenuItem(value: '${c['_id']}', child: Text('${c['name'] ?? ''}')),
              ],
              onChanged: (v) => setLocal(() => selected = v ?? ''),
            ),
            const SizedBox(height: 8),
            const Text(
              'Customers will see only categories that have items in the live menu.',
              style: TextStyle(fontSize: 10, color: Color(0xFF94A3B8)),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFF4D00)),
            onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, selected),
            child: const Text('COPY'),
          ),
        ],
      ),
    ),
  );
}
