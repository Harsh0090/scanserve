// CALL WAITER alerts for staff — port of the website dashboard layout
// (waiter 2026-12-04 + waitertoast 2026-12-04).
//
// A customer tapping the bell on the QR menu (or a TABLE_BUSY block) makes
// the server emit `waiter_called` to the restaurant room. It is socket-only
// (no FCM push), so it is picked up from the always-on root socket via
// [LiveEvents]. Website behaviour reproduced:
//   • order_ready sound
//   • dark toast at the TOP centre, one per table (a new call replaces it)
//   • stays 60 s or until OK
import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';

import '../../services/live_socket.dart';

class _WaiterAlert {
  final String table;
  final String reason;
  final String label;
  final DateTime at;
  _WaiterAlert(this.table, this.reason, this.label, this.at);
}

String waiterReasonIcon(String reason) =>
    reason == 'WATER' ? '💧' : reason == 'BILL' ? '🧾' : '🔔';

class WaiterAlertHost extends StatefulWidget {
  final Widget child;
  const WaiterAlertHost({super.key, required this.child});

  @override
  State<WaiterAlertHost> createState() => _WaiterAlertHostState();
}

class _WaiterAlertHostState extends State<WaiterAlertHost> {
  final Map<String, _WaiterAlert> _alerts = {};
  final Map<String, Timer> _timers = {};
  StreamSubscription<LiveEvent>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = LiveEvents.on({'waiter_called'}).listen((e) => _onCalled(e.data));
  }

  @override
  void dispose() {
    _sub?.cancel();
    for (final t in _timers.values) {
      t.cancel();
    }
    super.dispose();
  }

  Future<void> _playSound() async {
    try {
      final p = AudioPlayer();
      // mix with others: never interrupts a ringing order alarm
      await p.setAudioContext(
        AudioContextConfig(focus: AudioContextConfigFocus.mixWithOthers).build(),
      );
      await p.setReleaseMode(ReleaseMode.release);
      p.onPlayerComplete.first.then((_) => p.dispose());
      await p.play(AssetSource('sounds/order_ready.mp3'));
    } catch (e) {
      debugPrint('Waiter alert sound failed: $e');
    }
  }

  void _onCalled(dynamic data) {
    final d = (data is List && data.isNotEmpty) ? data.first : data;
    if (d is! Map) return;
    final table = '${d['tableNumber'] ?? ''}';
    final at = DateTime.tryParse('${d['at'] ?? ''}')?.toLocal() ?? DateTime.now();
    _playSound();
    if (!mounted) return;
    setState(() {
      _alerts[table] = _WaiterAlert(
        table,
        '${d['reason'] ?? 'WAITER'}',
        '${d['label'] ?? 'Calling waiter'}',
        at,
      );
    });
    _timers[table]?.cancel();
    _timers[table] = Timer(const Duration(seconds: 60), () => _dismiss(table));
  }

  void _dismiss(String table) {
    _timers.remove(table)?.cancel();
    if (mounted) setState(() => _alerts.remove(table));
  }

  String _fmt(DateTime d) {
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour < 12 ? 'am' : 'pm'}';
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Stack(
      children: [
        widget.child,
        if (_alerts.isNotEmpty)
          Positioned(
            top: top + 64,
            left: 12,
            right: 12,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final a in _alerts.values)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Center(child: _toast(a)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _toast(_WaiterAlert a) {
    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 380),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        decoration: BoxDecoration(
          color: const Color(0xFF0F172A),
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(color: Color(0x40000000), blurRadius: 40, offset: Offset(0, 10)),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${waiterReasonIcon(a.reason)} Table ${a.table}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${a.label} • ${_fmt(a.at)}',
                    style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            InkWell(
              onTap: () => _dismiss(a.table),
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withAlpha(30),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  'OK',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
