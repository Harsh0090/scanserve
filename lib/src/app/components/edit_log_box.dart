// "WHO EDITED this order" box — port of the website orders page
// (editpass 2026-12-05 + editserved 2026-12-05). Shows the last 3 entries of
// order.editLog, which the server appends after the edit-password check.
import 'package:flutter/material.dart';

/// JS-like number text: 120 → "120", 12.5 → "12.5", 120.0 → "120".
String _num(dynamic v) {
  final n = v is num ? v : num.tryParse('$v');
  if (n == null) return '$v';
  if (n == n.roundToDouble()) return n.toInt().toString();
  return n.toString();
}

/// en-IN `toLocaleTimeString({hour:'numeric', minute:'2-digit', hour12:true})`
/// → "3:05 pm".
String _time(dynamic at) {
  final d = DateTime.tryParse('${at ?? ''}')?.toLocal();
  if (d == null) return '';
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute.toString().padLeft(2, '0');
  return '$h:$m ${d.hour < 12 ? 'am' : 'pm'}';
}

String editLogLine(Map e) {
  final email = '${e['byEmail'] ?? ''}'.split('@').first;
  final role = '${e['byRole'] ?? ''}';
  final who = email.isNotEmpty ? email : (role.isNotEmpty ? role : 'Someone');
  final action = '${e['action'] ?? ''}';
  final change = num.tryParse('${e['amountChange'] ?? ''}') ?? 0;

  String what;
  if (action == 'PAYMENT_MODE_CHANGE') {
    final oldM = '${e['oldMethod'] ?? ''}';
    what = 'payment ${oldM.isEmpty ? '?' : oldM}→${e['newMethod'] ?? ''}';
  } else if (action == 'AMOUNT_CHANGE') {
    final tail = change < 0
        ? ' (give back ₹${_num(change.abs())})'
        : change > 0
            ? ' (collect ₹${_num(change)})'
            : '';
    what = 'bill ₹${_num(e['oldAmount'])}→₹${_num(e['newAmount'])}$tail';
  } else {
    final tail = change != 0
        ? ' (${change > 0 ? '+' : '−'}₹${_num(change.abs())})'
        : '';
    what = '${e['itemName'] ?? ''} qty ${_num(e['oldQty'])}→${_num(e['newQty'])}$tail';
  }
  return '✏️ $who ($role) · ${_time(e['at'])} · $what';
}

class EditLogBox extends StatelessWidget {
  final dynamic editLog;
  const EditLogBox({super.key, required this.editLog});

  @override
  Widget build(BuildContext context) {
    final log = editLog is List ? (editLog as List).whereType<Map>().toList() : const <Map>[];
    if (log.isEmpty) return const SizedBox.shrink();
    final last = log.length > 3 ? log.sublist(log.length - 3) : log;
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB), // amber-50
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFFDE68A)), // amber-200
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in last)
            Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                editLogLine(e),
                style: const TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF92400E), // amber-800
                  height: 1.25,
                ),
              ),
            ),
          if (log.length > 3)
            Text(
              '+${log.length - 3} earlier edits',
              style: const TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.bold,
                color: Color(0xFFD97706), // amber-600
              ),
            ),
        ],
      ),
    );
  }
}
