// Port of the website's app/dashboard/superadmin/page.js.
// Platform-wide stats for the superadmin account only (backend enforces it).
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../../utils/apiClient.dart';

const _orange = Color(0xFFFF5C00);

/// IST date as YYYY-MM-DD, [daysAgo] days back (same as the website's ist()).
String superAdminIstDate([int daysAgo = 0, DateTime? nowUtc]) {
  final t = (nowUtc ?? DateTime.now().toUtc())
      .add(const Duration(hours: 5, minutes: 30))
      .subtract(Duration(days: daysAgo));
  return '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
}

/// Query string for /api/superadmin/stats, or null when custom mode has no
/// start date yet (the website skips the fetch then).
String? superAdminQuery(String mode, String from, String to, [DateTime? nowUtc]) {
  if (mode == 'yesterday') {
    final d = superAdminIstDate(1, nowUtc);
    return '?from=$d&to=$d';
  }
  if (mode == 'custom') {
    if (from.isEmpty) return null;
    return '?from=$from&to=${to.isEmpty ? from : to}';
  }
  return '';
}

class SuperAdminPage extends StatefulWidget {
  const SuperAdminPage({super.key});

  @override
  State<SuperAdminPage> createState() => _SuperAdminPageState();
}

class _SuperAdminPageState extends State<SuperAdminPage> {
  Map<String, dynamic>? _d;
  String _err = '';
  String _mode = 'today';
  String _from = '';
  String _to = '';
  String _q = '';
  int _reqId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final qs = superAdminQuery(_mode, _from, _to);
    if (qs == null) return;
    final id = ++_reqId;
    try {
      final r = await apiFetch('/api/superadmin/stats$qs');
      if (!mounted || id != _reqId) return;
      setState(() {
        _d = r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
        _err = '';
      });
    } catch (e) {
      debugPrint('superadmin stats: $e');
      if (!mounted || id != _reqId) return;
      setState(() => _err = 'Could not load. Superadmin access only.');
    }
  }

  void _setMode(String m) {
    setState(() => _mode = m);
    _load();
  }

  Future<void> _pickDate(bool isFrom) async {
    final now = DateTime.now();
    DateTime? initial = DateTime.tryParse(isFrom ? _from : _to);
    final first = isFrom ? DateTime(2023) : (DateTime.tryParse(_from) ?? DateTime(2023));
    initial ??= first.isAfter(now) ? first : now;
    if (initial.isBefore(first)) initial = first;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: DateTime(now.year + 1),
    );
    if (picked == null) return;
    final s = '${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
    setState(() {
      if (isFrom) {
        _from = s;
        if (_to.isNotEmpty && _to.compareTo(s) < 0) _to = '';
      } else {
        _to = s;
      }
    });
    _load();
  }

  String get _label => _mode == 'today'
      ? 'today'
      : _mode == 'yesterday'
          ? 'yesterday'
          : 'selected dates';

  int _n(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

  @override
  Widget build(BuildContext context) {
    if (_err.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.all(24.r),
        child: Text(_err, style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.bold, color: Colors.red)),
      );
    }
    final d = _d;
    if (d == null) {
      return Padding(
        padding: EdgeInsets.all(24.r),
        child: Text('Loading...', style: TextStyle(fontSize: 13.sp, fontWeight: FontWeight.bold, color: Colors.grey)),
      );
    }
    final wide = MediaQuery.of(context).size.width >= 900;
    final plan = (d['planCounts'] is Map) ? d['planCounts'] as Map : const {};

    return RefreshIndicator(
      color: _orange,
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.all(16.r),
        children: [
          Text('SUPER ADMIN',
              style: TextStyle(fontSize: 22.sp, fontWeight: FontWeight.w900, letterSpacing: 2)),
          SizedBox(height: 16.h),
          _modeBar(),
          SizedBox(height: 16.h),
          _statGrid(wide, [
            _Stat('Cafe owners', '${d['owners'] ?? 0}', '${d['staffUsers'] ?? 0} staff/managers'),
            _Stat('Cafes (outlets)', '${d['cafes'] ?? 0}', '${d['activeCafes'] ?? 0} active'),
            _Stat('Orders $_label', '${d['ordersToday'] ?? 0}', '${d['cafesOrderingToday'] ?? 0} cafes ordering'),
            _Stat('Orders 7 / 30 days', '${d['orders7'] ?? 0} / ${d['orders30'] ?? 0}', null),
          ]),
          SizedBox(height: 12.h),
          _statGrid(wide, [
            _Stat('Paid active', '${plan['ACTIVE'] ?? 0}', null),
            _Stat('On trial', '${plan['TRIAL_ACTIVE'] ?? 0}', null),
            _Stat('Expired', '${plan['EXPIRED'] ?? 0}', null),
            _Stat('Suspended', '${plan['SUSPENDED'] ?? 0}', null),
          ]),
          SizedBox(height: 16.h),
          _dailyCard(d),
          SizedBox(height: 16.h),
          _topCard(d),
          SizedBox(height: 16.h),
          _orgCard(d),
          SizedBox(height: 24.h),
        ],
      ),
    );
  }

  Widget _modeBar() {
    return Wrap(
      spacing: 8.w,
      runSpacing: 8.h,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final m in const ['today', 'yesterday', 'custom'])
          GestureDetector(
            onTap: () => _setMode(m),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 8.h),
              decoration: BoxDecoration(
                color: _mode == m ? _orange : Colors.white,
                borderRadius: BorderRadius.circular(30.r),
                border: Border.all(color: _mode == m ? _orange : const Color(0xFFE2E8F0)),
              ),
              child: Text(m.toUpperCase(),
                  style: TextStyle(
                    fontSize: 11.sp,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    color: _mode == m ? Colors.white : const Color(0xFF64748B),
                  )),
            ),
          ),
        if (_mode == 'custom') ...[
          _dateBox(_from.isEmpty ? 'From' : _from, () => _pickDate(true)),
          Text('to', style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold, color: Colors.grey)),
          _dateBox(_to.isEmpty ? 'To' : _to, () => _pickDate(false)),
        ],
      ],
    );
  }

  Widget _dateBox(String text, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 8.h),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12.r),
          border: Border.all(color: const Color(0xFFE2E8F0)),
        ),
        child: Text(text, style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
      ),
    );
  }

  Widget _card({required Widget child}) => Container(
        width: double.infinity,
        padding: EdgeInsets.all(18.r),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24.r),
          border: Border.all(color: const Color(0xFFF1F5F9)),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 6)],
        ),
        child: child,
      );

  Widget _caption(String t) => Text(t.toUpperCase(),
      style: TextStyle(
          fontSize: 11.sp, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: const Color(0xFF94A3B8)));

  Widget _statGrid(bool wide, List<_Stat> stats) {
    return GridView.count(
      crossAxisCount: wide ? 4 : 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 12.h,
      crossAxisSpacing: 12.w,
      childAspectRatio: wide ? 2.0 : 1.45,
      children: [
        for (final s in stats)
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _caption(s.label),
                SizedBox(height: 4.h),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(s.value, style: TextStyle(fontSize: 26.sp, fontWeight: FontWeight.w900)),
                ),
                if (s.sub != null)
                  Padding(
                    padding: EdgeInsets.only(top: 2.h),
                    child: Text(s.sub!.toUpperCase(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 9.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _dailyCard(Map<String, dynamic> d) {
    final daily = (d['daily'] is List ? d['daily'] as List : const []).whereType<Map>().toList();
    final max = daily.fold<int>(1, (m, x) => _n(x['orders']) > m ? _n(x['orders']) : m);
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _caption('Daily orders (30 days)'),
          SizedBox(height: 12.h),
          SizedBox(
            height: 128.h,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final x in daily)
                  Expanded(
                    child: Tooltip(
                      message: '${x['date']}: ${_n(x['orders'])} orders, ${_n(x['cafes'])} cafes',
                      triggerMode: TooltipTriggerMode.tap,
                      child: Container(
                        margin: EdgeInsets.symmetric(horizontal: 1.w),
                        height: 128.h * _n(x['orders']) / max,
                        decoration: BoxDecoration(
                          color: _orange,
                          borderRadius: BorderRadius.vertical(top: Radius.circular(3.r)),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _topCard(Map<String, dynamic> d) {
    final top = (d['topToday'] is List ? d['topToday'] as List : const []).whereType<Map>().toList();
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _caption('Top cafes $_label'),
          SizedBox(height: 8.h),
          if (top.isEmpty)
            Text('No orders in this period.',
                style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold, color: const Color(0xFF94A3B8))),
          for (var i = 0; i < top.length; i++)
            Container(
              padding: EdgeInsets.symmetric(vertical: 8.h),
              decoration: BoxDecoration(
                border: i == top.length - 1
                    ? null
                    : const Border(bottom: BorderSide(color: Color(0xFFF8FAFC))),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${top[i]['name'] ?? ''}${(top[i]['city'] ?? '').toString().isNotEmpty ? ' · ${top[i]['city']}' : ''}',
                      style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w900),
                    ),
                  ),
                  Text('${top[i]['orders'] ?? 0}',
                      style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w900, color: _orange)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _orgCard(Map<String, dynamic> d) {
    final all = (d['orgList'] is List ? d['orgList'] as List : const []).whereType<Map>().toList();
    final q = _q.toLowerCase();
    final rows = all
        .where((o) => q.isEmpty || '${o['name'] ?? ''} ${o['phone'] ?? ''}'.toLowerCase().contains(q))
        .toList();
    final head = TextStyle(
        fontSize: 10.sp, fontWeight: FontWeight.w900, letterSpacing: 1.5, color: const Color(0xFF94A3B8));
    final cell = TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold);

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8.w,
            runSpacing: 8.h,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _caption('All businesses (${d['organizations'] ?? all.length})'),
              SizedBox(
                width: 230.w,
                child: TextField(
                  onChanged: (v) => setState(() => _q = v),
                  style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search name or mobile',
                    contentPadding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12.r),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12.r),
                      borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
                    ),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 12.h),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 32.h,
              dataRowMinHeight: 36.h,
              dataRowMaxHeight: 44.h,
              horizontalMargin: 0,
              columnSpacing: 18.w,
              columns: [
                DataColumn(label: Text('NAME', style: head)),
                DataColumn(label: Text('MOBILE', style: head)),
                DataColumn(label: Text('PLAN', style: head)),
                DataColumn(label: Text('STATUS', style: head)),
                DataColumn(label: Text('ENDS', style: head)),
                DataColumn(label: Text('ORDERS', style: head), numeric: true),
              ],
              rows: [
                for (final o in rows)
                  DataRow(cells: [
                    DataCell(Text('${o['name'] ?? ''}${o['hasGames'] == true ? ' 🎮' : ''}', style: cell)),
                    DataCell(Text('${(o['phone'] ?? '').toString().isEmpty ? '-' : o['phone']}', style: cell)),
                    DataCell(Text('${o['plan'] ?? ''}', style: cell)),
                    DataCell(Text('${o['status'] ?? ''}',
                        style: cell.copyWith(
                          color: (o['status'] == 'ACTIVE' || o['status'] == 'TRIAL_ACTIVE')
                              ? const Color(0xFF059669)
                              : Colors.red,
                        ))),
                    DataCell(Text(_endsOn(o['endsOn']), style: cell)),
                    DataCell(Text('${o['ordersToday'] ?? 0}',
                        style: cell.copyWith(fontWeight: FontWeight.w900, color: _orange))),
                  ]),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// en-IN toLocaleDateString → d/m/yyyy (browser local time).
  String _endsOn(dynamic v) {
    if (v == null || '$v'.isEmpty) return '-';
    final t = DateTime.tryParse('$v');
    if (t == null) return '-';
    final l = t.toLocal();
    return '${l.day}/${l.month}/${l.year}';
  }
}

class _Stat {
  final String label;
  final String value;
  final String? sub;
  const _Stat(this.label, this.value, this.sub);
}
