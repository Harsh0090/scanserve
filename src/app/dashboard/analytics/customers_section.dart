// Analytics → "Customers" tab and the "Game Income" card — ports of the
// website's dashboard/analytics/CustomersSection.js and GameIncomeCard.js.
// Props: branchId ("ALL" or a branch _id), startDate / endDate (YYYY-MM-DD).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../utils/apiClient.dart';

const _pageSize = 25;
const _orange = Color(0xFFFF5C00);

String _inr(dynamic n, {int decimals = 0}) {
  final v = n is num ? n : num.tryParse('$n') ?? 0;
  final fixed = decimals == 0 ? v.round().toString() : v.toStringAsFixed(decimals);
  // Indian grouping: 12,34,567
  final neg = fixed.startsWith('-');
  final body = neg ? fixed.substring(1) : fixed;
  final parts = body.split('.');
  var intPart = parts[0];
  String grouped;
  if (intPart.length <= 3) {
    grouped = intPart;
  } else {
    final last3 = intPart.substring(intPart.length - 3);
    var rest = intPart.substring(0, intPart.length - 3);
    final chunks = <String>[];
    while (rest.length > 2) {
      chunks.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) chunks.insert(0, rest);
    grouped = '${chunks.join(',')},$last3';
  }
  var dec = parts.length > 1 ? parts[1].replaceFirst(RegExp(r'0+$'), '') : '';
  return '${neg ? '-' : ''}₹$grouped${dec.isNotEmpty ? '.$dec' : ''}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "05 Dec 2026" (website en-IN 2-digit / short month / numeric).
String customerDate(dynamic d) {
  final t = DateTime.tryParse('${d ?? ''}')?.toLocal();
  if (t == null) return '-';
  return '${t.day.toString().padLeft(2, '0')} ${_months[t.month - 1]} ${t.year}';
}

num _n(dynamic v) => v is num ? v : num.tryParse('$v') ?? 0;
num _spendOf(Map c) => _n(c['totalSpent']) + _n(c['payLater']);
DateTime _lastVisit(Map c) =>
    DateTime.tryParse('${c['lastVisit'] ?? ''}') ?? DateTime.fromMillisecondsSinceEpoch(0);

/// Sorts a copy of [customers] the website way: visits | spend | recent.
List<Map> sortCustomers(Iterable<Map> customers, String sortBy) {
  final arr = [...customers];
  if (sortBy == 'spend') {
    arr.sort((a, b) => _spendOf(b).compareTo(_spendOf(a)));
  } else if (sortBy == 'recent') {
    arr.sort((a, b) => _lastVisit(b).compareTo(_lastVisit(a)));
  } else {
    arr.sort((a, b) {
      final v = _n(b['visits']).compareTo(_n(a['visits']));
      return v != 0 ? v : _n(b['totalSpent']).compareTo(_n(a['totalSpent']));
    });
  }
  return arr;
}

/// Website search: name contains the text, or phone contains its digits.
bool customerMatches(Map c, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  final digits = q.replaceAll(RegExp(r'\D'), '');
  return '${c['name'] ?? ''}'.toLowerCase().contains(q) ||
      '${c['phone'] ?? ''}'.contains(digits.isNotEmpty ? digits : q);
}

String customersCsv(List<Map> list) {
  final rows = <List<String>>[
    ['Name', 'Phone', 'Visits', 'Orders', 'Total Spent', 'Pay Later', 'First Visit', 'Last Visit'],
    for (final c in list)
      [
        '"${'${c['name'] ?? ''}'.replaceAll('"', '""')}"',
        '${c['phone'] ?? ''}',
        '${c['visits'] ?? 0}',
        '${c['orders'] ?? 0}',
        '${c['totalSpent'] ?? 0}',
        '${c['payLater'] ?? 0}',
        customerDate(c['firstVisit']),
        customerDate(c['lastVisit']),
      ],
  ];
  return rows.map((r) => r.join(',')).join('\n');
}

Uri whatsAppLink(Map c) {
  final name = '${c['name'] ?? ''}';
  final msg = "Hi ${name.isNotEmpty && name != 'Guest' ? name : ''}, thank you for visiting us! "
          "We'd love to see you again 😊"
      .replaceFirst('Hi ,', 'Hi,');
  return Uri.parse('https://wa.me/91${c['phone']}?text=${Uri.encodeComponent(msg)}');
}

class CustomersSection extends StatefulWidget {
  final String branchId;
  final String startDate;
  final String endDate;
  const CustomersSection({
    super.key,
    required this.branchId,
    required this.startDate,
    required this.endDate,
  });

  @override
  State<CustomersSection> createState() => _CustomersSectionState();
}

class _CustomersSectionState extends State<CustomersSection> {
  Map? _data;
  bool _loading = false;
  String _error = '';
  String _query = '';
  String _sortBy = 'visits';
  int _visible = _pageSize;
  int _req = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(CustomersSection old) {
    super.didUpdateWidget(old);
    if (old.branchId != widget.branchId ||
        old.startDate != widget.startDate ||
        old.endDate != widget.endDate) {
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.branchId.isEmpty) return;
    final req = ++_req;
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final res = await apiFetch('/api/analytics/customers?restaurantId=${widget.branchId}'
          '&startDate=${widget.startDate}&endDate=${widget.endDate}');
      if (!mounted || req != _req) return;
      setState(() {
        _data = res is Map ? res : {};
        _visible = _pageSize;
      });
    } catch (e) {
      if (!mounted || req != _req) return;
      final m = e is ApiException ? e.message : '$e'.replaceFirst('Exception: ', '');
      setState(() => _error = m.isEmpty ? 'Failed to load customers' : m);
    } finally {
      if (mounted && req == _req) setState(() => _loading = false);
    }
  }

  List<Map> get _customers =>
      ((_data?['customers'] as List?) ?? const []).whereType<Map>().toList();

  Future<void> _exportCsv(List<Map> list) async {
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/customers_${widget.startDate}_to_${widget.endDate}.csv');
      await file.writeAsString(customersCsv(list));
      await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'text/csv')]));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not export CSV: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 100.h),
        child: const Center(child: CircularProgressIndicator(color: Colors.orange)),
      );
    }
    if (_error.isNotEmpty) {
      return _card(
        child: Center(
          child: Text(_error,
              style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w900, color: Colors.red)),
        ),
      );
    }
    if (_data == null) return const SizedBox.shrink();

    final s = _data!['summary'] is Map ? _data!['summary'] as Map : const {};
    final customers = _customers;
    final top5 = sortCustomers(customers, _sortBy).take(5).toList();
    final list = sortCustomers(customers.where((c) => customerMatches(c, _query)), _sortBy);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(builder: (ctx, c) {
          final cols = c.maxWidth < 550 ? 1 : c.maxWidth < 950 ? 2 : 4;
          final stats = [
            _miniStat('Unique Customers', '${s['uniqueCustomers'] ?? 0}', LucideIcons.users),
            _miniStat('New Customers', '${s['newCustomers'] ?? 0}', LucideIcons.userPlus),
            _miniStat('Repeat Customers', '${s['repeatCustomers'] ?? 0}', LucideIcons.repeat),
            _miniStat('Orders Without Phone', '${s['ordersWithoutPhone'] ?? 0}', LucideIcons.phoneOff),
          ];
          return GridView.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: 16.r,
              crossAxisSpacing: 16.r,
              mainAxisExtent: 105,
            ),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: stats.length,
            itemBuilder: (_, i) => stats[i],
          );
        }),
        SizedBox(height: 24.h),
        _topCustomers(top5),
        SizedBox(height: 24.h),
        _allCustomers(list),
      ],
    );
  }

  Widget _card({required Widget child}) => Container(
        padding: EdgeInsets.all(24.r),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(40.r),
          border: Border.all(color: const Color(0xFFF1F5F9)),
        ),
        child: child,
      );

  Widget _miniStat(String title, String value, IconData icon) => Container(
        padding: EdgeInsets.all(20.r),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(32.r),
          border: Border.all(color: const Color(0xFFF1F5F9)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title.toUpperCase(),
                      style: TextStyle(
                          fontSize: 11.sp,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.5,
                          color: const Color(0xFF94A3B8))),
                  SizedBox(height: 4.h),
                  Text(value,
                      style: TextStyle(fontSize: 28.sp, fontWeight: FontWeight.w900, letterSpacing: -1)),
                ],
              ),
            ),
            Container(
              padding: EdgeInsets.all(12.r),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF7ED),
                borderRadius: BorderRadius.circular(16.r),
              ),
              child: Icon(icon, size: 20.sp, color: _orange),
            ),
          ],
        ),
      );

  Widget _heading(String title, String sub) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title.toUpperCase(),
              style: TextStyle(
                  fontSize: 20.sp, fontWeight: FontWeight.w900, color: const Color(0xFF1E293B))),
          Text(sub.toUpperCase(),
              style: TextStyle(
                  fontSize: 12.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
        ],
      );

  Widget _topCustomers(List<Map> top5) {
    final maxVisits = top5.fold<num>(1, (m, c) => _n(c['visits']) > m ? _n(c['visits']) : m);
    final maxSpend = top5.fold<num>(1, (m, c) => _spendOf(c) > m ? _spendOf(c) : m);
    final rangeStart = DateTime.tryParse(widget.startDate)?.millisecondsSinceEpoch ?? 0;
    final rangeEnd = (DateTime.tryParse(widget.endDate)?.millisecondsSinceEpoch ?? 0) + 86400000;
    double barPct(Map c) {
      if (_sortBy == 'spend') return (_spendOf(c) / maxSpend * 100).toDouble();
      if (_sortBy == 'recent') {
        final span = (rangeEnd - rangeStart).clamp(1, 1 << 62);
        return ((_lastVisit(c).millisecondsSinceEpoch - rangeStart) / span * 100)
            .clamp(6, 100)
            .toDouble();
      }
      return (_n(c['visits']) / maxVisits * 100).toDouble();
    }

    final subtitle = _sortBy == 'spend'
        ? 'Highest spend in selected dates'
        : _sortBy == 'recent'
            ? 'Most recent visitors in selected dates'
            : 'Most visits in selected dates';

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: _heading('Top Customers', subtitle)),
              Container(
                padding: EdgeInsets.all(8.r),
                decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED), borderRadius: BorderRadius.circular(12.r)),
                child: Icon(LucideIcons.crown, size: 16.sp, color: _orange),
              ),
            ],
          ),
          SizedBox(height: 20.h),
          if (top5.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 24.h),
              child: Text('No customers with phone numbers in this date range.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 14.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
            )
          else
            for (var i = 0; i < top5.length; i++) ...[
              if (i > 0) SizedBox(height: 16.h),
              Row(
                children: [
                  Container(
                    width: 32.r,
                    height: 32.r,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: i == 0 ? _orange : const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(12.r),
                    ),
                    child: Text('${i + 1}',
                        style: TextStyle(
                            fontSize: 12.sp,
                            fontWeight: FontWeight.w900,
                            color: i == 0 ? Colors.white : const Color(0xFF64748B))),
                  ),
                  SizedBox(width: 12.w),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text('${top5[i]['name'] ?? ''}'.toUpperCase(),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 14.sp,
                                      fontWeight: FontWeight.w900,
                                      color: const Color(0xFF1E293B))),
                            ),
                            SizedBox(width: 8.w),
                            Text(
                              '${_sortBy == 'recent' ? '${customerDate(top5[i]['lastVisit'])} · ' : ''}'
                              '${top5[i]['visits']} visit${_n(top5[i]['visits']) > 1 ? 's' : ''} · '
                              '${_inr(_spendOf(top5[i]))}',
                              style: TextStyle(
                                  fontSize: 12.sp,
                                  fontWeight: FontWeight.w900,
                                  color: const Color(0xFF64748B)),
                            ),
                          ],
                        ),
                        SizedBox(height: 6.h),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(99),
                          child: LinearProgressIndicator(
                            value: barPct(top5[i]) / 100,
                            minHeight: 8.h,
                            backgroundColor: const Color(0xFFF8FAFC),
                            color: i == 0 ? _orange : const Color(0xFFFDBA74),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
        ],
      ),
    );
  }

  Widget _allCustomers(List<Map> list) {
    final shown = list.take(_visible).toList();
    TextStyle small(Color c, {FontWeight w = FontWeight.bold}) =>
        TextStyle(fontSize: 12.sp, fontWeight: w, color: c);

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _heading('All Customers', '${list.length} found'),
          SizedBox(height: 12.h),
          Wrap(
            spacing: 8.w,
            runSpacing: 8.h,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 210.w,
                child: TextField(
                  onChanged: (v) => setState(() {
                    _query = v;
                    _visible = _pageSize;
                  }),
                  style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search name or phone...',
                    prefixIcon: Icon(LucideIcons.search, size: 14.sp, color: const Color(0xFF94A3B8)),
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    contentPadding: EdgeInsets.symmetric(vertical: 10.h),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12.r),
                      borderSide: const BorderSide(color: Color(0xFFF1F5F9)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12.r),
                      borderSide: const BorderSide(color: Color(0xFFF1F5F9)),
                    ),
                  ),
                ),
              ),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 12.w),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  border: Border.all(color: const Color(0xFFF1F5F9)),
                  borderRadius: BorderRadius.circular(12.r),
                ),
                child: DropdownButton<String>(
                  value: _sortBy,
                  underline: const SizedBox.shrink(),
                  style: small(const Color(0xFF475569), w: FontWeight.w900),
                  items: const [
                    DropdownMenuItem(value: 'visits', child: Text('Most visits')),
                    DropdownMenuItem(value: 'spend', child: Text('Highest spend')),
                    DropdownMenuItem(value: 'recent', child: Text('Recent first')),
                  ],
                  onChanged: (v) => setState(() => _sortBy = v ?? 'visits'),
                ),
              ),
              ElevatedButton.icon(
                onPressed: list.isEmpty ? null : () => _exportCsv(list),
                icon: Icon(LucideIcons.download, size: 13.sp),
                label: Text('CSV', style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF0F172A),
                  foregroundColor: Colors.white,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
                ),
              ),
            ],
          ),
          SizedBox(height: 16.h),
          if (list.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(vertical: 40.h),
              child: Text('No customers found.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 14.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
            )
          else ...[
            for (var i = 0; i < shown.length; i++) ...[
              if (i > 0) const Divider(height: 1, color: Color(0xFFF1F5F9)),
              _customerRow(shown[i], small),
            ],
            if (_visible < list.length)
              Padding(
                padding: EdgeInsets.only(top: 16.h),
                child: Center(
                  child: TextButton(
                    onPressed: () => setState(() => _visible += _pageSize),
                    style: TextButton.styleFrom(
                      backgroundColor: const Color(0xFFF1F5F9),
                      padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
                    ),
                    child: Text('Show more (${list.length - _visible} left)',
                        style: small(const Color(0xFF475569), w: FontWeight.w900)),
                  ),
                ),
              ),
          ],
          SizedBox(height: 20.h),
          Text(
            'Only served orders with a valid 10-digit phone number are counted. '
            'Visits = number of different days a customer ordered.',
            style: TextStyle(
                fontSize: 10.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8)),
          ),
        ],
      ),
    );
  }

  Widget _customerRow(Map c, TextStyle Function(Color, {FontWeight w}) small) {
    final isNew = c['isNew'] == true;
    final payLater = _n(c['payLater']);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 4.w, vertical: 12.h),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text('${c['name'] ?? ''}'.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 14.sp,
                              fontWeight: FontWeight.w900,
                              color: const Color(0xFF1E293B))),
                    ),
                    SizedBox(width: 6.w),
                    Container(
                      padding: EdgeInsets.symmetric(horizontal: 6.w, vertical: 2.h),
                      decoration: BoxDecoration(
                        color: isNew ? const Color(0xFF10B981) : const Color(0xFFFFEDD5),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(isNew ? 'NEW' : 'REPEAT',
                          style: TextStyle(
                              fontSize: 8.sp,
                              fontWeight: FontWeight.w900,
                              color: isNew ? Colors.white : const Color(0xFFC2410C))),
                    ),
                  ],
                ),
                SizedBox(height: 2.h),
                Text('${c['phone'] ?? ''}', style: small(const Color(0xFF64748B))),
                SizedBox(height: 2.h),
                Text.rich(
                  TextSpan(children: [
                    TextSpan(text: 'Visits: ', style: small(const Color(0xFF94A3B8))),
                    TextSpan(
                        text: '${c['visits'] ?? 0}   ',
                        style: small(const Color(0xFF334155), w: FontWeight.w900)),
                    TextSpan(text: 'Orders: ', style: small(const Color(0xFF94A3B8))),
                    TextSpan(
                        text: '${c['orders'] ?? 0}   ',
                        style: small(const Color(0xFF334155), w: FontWeight.w900)),
                    TextSpan(
                        text: _inr(c['totalSpent']),
                        style: small(const Color(0xFF0F172A), w: FontWeight.w900)),
                  ]),
                ),
                if (payLater > 0)
                  Text('+${_inr(payLater)} pay later',
                      style: TextStyle(
                          fontSize: 9.sp,
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFFD97706))),
                Text(customerDate(c['lastVisit']),
                    style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.bold,
                        color: const Color(0xFF94A3B8))),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Message on WhatsApp',
            onPressed: () => launchUrl(whatsAppLink(c), mode: LaunchMode.externalApplication),
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xFFECFDF5),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
            ),
            icon: Icon(LucideIcons.messageCircle, size: 15.sp, color: const Color(0xFF059669)),
          ),
        ],
      ),
    );
  }
}

/// "Game Income" stat card (only shown when user.hasGames).
class GameIncomeCard extends StatefulWidget {
  final String branchId;
  final String startDate;
  final String endDate;
  const GameIncomeCard({
    super.key,
    required this.branchId,
    required this.startDate,
    required this.endDate,
  });

  @override
  State<GameIncomeCard> createState() => _GameIncomeCardState();
}

class _GameIncomeCardState extends State<GameIncomeCard> {
  Map? _data;
  bool _failed = false;
  bool _open = false;
  int _req = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(GameIncomeCard old) {
    super.didUpdateWidget(old);
    if (old.branchId != widget.branchId ||
        old.startDate != widget.startDate ||
        old.endDate != widget.endDate) {
      _load();
    }
  }

  Future<void> _load() async {
    if (widget.branchId.isEmpty) return;
    final req = ++_req;
    try {
      final res = await apiFetch('/api/analytics/games?restaurantId=${widget.branchId}'
          '&startDate=${widget.startDate}&endDate=${widget.endDate}');
      if (mounted && req == _req) {
        setState(() {
          _data = res is Map ? res : null;
          _failed = false;
        });
      }
    } catch (e) {
      debugPrint('Game income error: $e');
      if (mounted && req == _req) {
        setState(() {
          _data = null;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = TextStyle(
        fontSize: 11.sp,
        fontWeight: FontWeight.w900,
        letterSpacing: 1.5,
        color: const Color(0xFF94A3B8));
    final box = BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(32.r),
      border: Border.all(color: _failed ? const Color(0xFFFEE2E2) : const Color(0xFFF1F5F9)),
    );

    if (_data == null) {
      if (!_failed) return const SizedBox.shrink();
      return Container(
        padding: EdgeInsets.all(24.r),
        decoration: box,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GAME INCOME', style: label),
            SizedBox(height: 8.h),
            Text('Could not load. Check the /api/analytics/games route and restart the backend.',
                style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold, color: Colors.red)),
          ],
        ),
      );
    }

    final d = _data!;
    final by = d['byMethod'] is Map ? d['byMethod'] as Map : const {};
    final sessions = _n(d['sessions']);
    final methods = [
      ('Cash', by['CASH'], const Color(0xFF10B981)),
      ('UPI', by['UPI'], _orange),
      ('Card', by['CARD'], const Color(0xFF3B82F6)),
    ];
    Widget line(String l, dynamic v, {Color? dot, Color? color}) => Padding(
          padding: EdgeInsets.only(top: 6.h),
          child: Row(
            children: [
              if (dot != null) ...[
                Container(
                    width: 6, height: 6, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                SizedBox(width: 8.w),
              ],
              Expanded(
                child: Text(l.toUpperCase(),
                    style: TextStyle(
                        fontSize: 11.sp,
                        fontWeight: FontWeight.w900,
                        color: color ?? const Color(0xFF64748B))),
              ),
              Text(_inr(v, decimals: 2),
                  style: TextStyle(
                      fontSize: 12.sp,
                      fontWeight: FontWeight.w900,
                      color: color ?? const Color(0xFF1E293B))),
            ],
          ),
        );

    return Container(
      padding: EdgeInsets.all(24.r),
      decoration: box,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('GAME INCOME', style: label),
                    Text(_inr(d['totalIncome'], decimals: 2),
                        style: TextStyle(fontSize: 28.sp, fontWeight: FontWeight.w900, letterSpacing: -1)),
                    Text('$sessions SESSION${sessions == 1 ? '' : 'S'} · ${d['totalMinutes'] ?? 0} MIN',
                        style: TextStyle(
                            fontSize: 10.sp,
                            fontWeight: FontWeight.bold,
                            color: const Color(0xFF94A3B8))),
                  ],
                ),
              ),
              Container(
                padding: EdgeInsets.all(12.r),
                decoration: BoxDecoration(
                    color: const Color(0xFFFFF7ED), borderRadius: BorderRadius.circular(16.r)),
                child: Icon(LucideIcons.gamepad2, size: 20.sp, color: _orange),
              ),
            ],
          ),
          SizedBox(height: 12.h),
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Row(
              children: [
                Expanded(child: Text(_open ? 'HIDE SPLIT' : 'CASH / UPI / CARD', style: label.copyWith(fontSize: 10.sp))),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: Icon(LucideIcons.chevronDown, size: 14.sp, color: const Color(0xFF94A3B8)),
                ),
              ],
            ),
          ),
          if (_open) ...[
            for (final m in methods) line(m.$1, m.$2, dot: m.$3),
            if (_n(d['notRecorded']) > 0) line('Older (method not recorded)', d['notRecorded']),
            if (_n(d['payLaterPending']) > 0)
              line('Pay Later pending', d['payLaterPending'], color: const Color(0xFFD97706)),
          ],
        ],
      ),
    );
  }
}
