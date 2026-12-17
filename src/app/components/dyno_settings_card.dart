// ZOMATO / SWIGGY (via Dyno APIs) settings card for the owner — port of the
// website's components/DynoSettingsCard.jsx. Shows the "Webhook Host Url" to
// paste into the Dyno desktop app, the Zomato/Swiggy IDs and whether the Dyno
// app is connected (it calls our server every 30 s).
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../utils/apiClient.dart';
import '../context/AuthContext.dart';

String? dynoTimeAgo(dynamic d, {DateTime? now}) {
  if (d == null) return null;
  final t = DateTime.tryParse('$d')?.toLocal();
  if (t == null) return null;
  final s = ((now ?? DateTime.now()).difference(t).inMilliseconds / 1000).round();
  if (s < 60) return '${s}s ago';
  if (s < 3600) return '${(s / 60).round()} min ago';
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.day}/${t.month}/${t.year}, $h:${two(t.minute)}:${two(t.second)} '
      '${t.hour < 12 ? 'am' : 'pm'}';
}

class DynoSettingsCard extends ConsumerStatefulWidget {
  const DynoSettingsCard({super.key});

  @override
  ConsumerState<DynoSettingsCard> createState() => _DynoSettingsCardState();
}

class _DynoSettingsCardState extends ConsumerState<DynoSettingsCard> {
  Map? _link;
  final _zomato = TextEditingController();
  final _swiggy = TextEditingController();
  final _prep = TextEditingController(text: '20');
  bool _showUrl = false;
  bool _saving = false;

  bool get _isOwner {
    final role = '${ref.read(authProvider).user?['role'] ?? ''}';
    return role == 'owner' || role == 'superadmin';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isOwner) _load();
    });
  }

  @override
  void dispose() {
    _zomato.dispose();
    _swiggy.dispose();
    _prep.dispose();
    super.dispose();
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: error ? Colors.red.shade700 : const Color(0xFF0F172A),
    ));
  }

  String _err(Object e) =>
      e is ApiException ? e.message : '$e'.replaceFirst('Exception: ', '');

  void _apply(Map link) {
    _link = link;
    _zomato.text = '${link['zomatoResId'] ?? ''}';
    _swiggy.text = '${link['swiggyResId'] ?? ''}';
    _prep.text = '${link['prepTime'] ?? 20}';
  }

  Future<void> _load() async {
    try {
      final r = await apiFetch('/api/dyno/link');
      final link = r is Map ? r['link'] : null;
      if (mounted && link is Map) setState(() => _apply(link));
    } catch (e) {
      final m = _err(e);
      _toast(m.isEmpty ? 'Could not load Zomato / Swiggy settings' : m, error: true);
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final r = await apiFetch('/api/dyno/link', method: 'PATCH', data: {
        'zomatoResId': _zomato.text.trim(),
        'swiggyResId': _swiggy.text.trim(),
        'prepTime': num.tryParse(_prep.text.trim()) ?? 0,
      });
      final link = r is Map ? r['link'] : null;
      if (mounted && link is Map) setState(() => _apply(link));
      _toast('Zomato / Swiggy settings saved');
    } catch (e) {
      final m = _err(e);
      _toast(m.isEmpty ? 'Could not save' : m, error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _copyUrl() async {
    final url = '${_link?['webhookUrl'] ?? ''}';
    try {
      await Clipboard.setData(ClipboardData(text: url));
      _toast('Webhook address copied');
    } catch (_) {
      setState(() => _showUrl = true);
      _toast('Select and copy the address');
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(authProvider);
    if (!_isOwner) return const SizedBox.shrink();
    final link = _link;

    return Container(
      width: double.infinity,
      margin: EdgeInsets.only(bottom: 24.h),
      padding: EdgeInsets.all(20.r),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24.r),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(color: Colors.black.withAlpha(5), blurRadius: 16.r, offset: Offset(0, 4.h)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Zomato & Swiggy orders',
                        style: TextStyle(
                            fontSize: 16.sp,
                            fontWeight: FontWeight.w900,
                            color: const Color(0xFF0F172A))),
                    SizedBox(height: 4.h),
                    Text('THROUGH THE DYNO APIS APP ON YOUR CAFE PC',
                        style: TextStyle(
                            fontSize: 10.sp,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 1.5,
                            color: const Color(0xFF94A3B8))),
                  ],
                ),
              ),
              IconButton(
                onPressed: _load,
                tooltip: 'Refresh',
                icon: Icon(LucideIcons.refreshCw, size: 15.sp, color: const Color(0xFF64748B)),
                style: IconButton.styleFrom(
                  side: const BorderSide(color: Color(0xFFE2E8F0)),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
                ),
              ),
            ],
          ),
          SizedBox(height: 16.h),
          if (link == null)
            Text('Loading...', style: TextStyle(fontSize: 14.sp, color: const Color(0xFF94A3B8)))
          else ..._body(link),
        ],
      ),
    );
  }

  List<Widget> _body(Map link) {
    final lastSeen = DateTime.tryParse('${link['lastSeenAt'] ?? ''}');
    final connected = lastSeen != null &&
        DateTime.now().difference(lastSeen.toLocal()) < const Duration(minutes: 2);
    final statusText = connected
        ? '● Dyno app connected (last contact ${dynoTimeAgo(link['lastSeenAt'])})'
        : link['lastSeenAt'] != null
            ? 'Dyno app not connected right now (last contact ${dynoTimeAgo(link['lastSeenAt'])}). Keep the cafe PC and Dyno app on.'
            : 'Dyno app has not connected yet. 1) Dyno app → Home: add your Dyno Access Token + Zomato/Swiggy ID. 2) Dyno app → Webhook Docs: switch on, paste the address below, Save (on your own PC write 127.0.0.1 instead of localhost).';
    final fg = connected ? const Color(0xFF047857) : const Color(0xFFB45309);
    final url = '${link['webhookUrl'] ?? ''}';

    InputDecoration deco({String? hint}) => InputDecoration(
          isDense: true,
          hintText: hint,
          hintStyle: TextStyle(fontSize: 13.sp, color: const Color(0xFF94A3B8)),
          contentPadding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12.r),
            borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12.r),
            borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
          ),
        );
    Widget label(String t) => Padding(
          padding: EdgeInsets.only(bottom: 4.h),
          child: Text(t,
              style: TextStyle(
                  fontSize: 11.sp,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5,
                  color: const Color(0xFF64748B))),
        );
    Widget field(String t, TextEditingController c, {String? hint, bool number = false}) =>
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            label(t),
            TextField(
              controller: c,
              keyboardType: number ? TextInputType.number : TextInputType.text,
              style: TextStyle(fontSize: 14.sp, fontWeight: FontWeight.w600, color: const Color(0xFF1E293B)),
              decoration: deco(hint: hint),
            ),
          ],
        );

    return [
      Container(
        padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 12.h),
        decoration: BoxDecoration(
          color: connected ? const Color(0xFFECFDF5) : const Color(0xFFFFFBEB),
          borderRadius: BorderRadius.circular(12.r),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(statusText,
                style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold, color: fg)),
            if (link['lastOrderAt'] != null)
              Text('Last online order: ${dynoTimeAgo(link['lastOrderAt'])}',
                  style: TextStyle(
                      fontSize: 12.sp,
                      fontWeight: FontWeight.w600,
                      color: fg.withValues(alpha: 0.8))),
          ],
        ),
      ),
      SizedBox(height: 16.h),
      label('WEBHOOK HOST URL (PASTE IN DYNO APP)'),
      Row(
        children: [
          Expanded(
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 12.w, vertical: 10.h),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                border: Border.all(color: const Color(0xFFE2E8F0)),
                borderRadius: BorderRadius.circular(12.r),
              ),
              child: SelectableText(
                _showUrl ? url : '•' * url.length.clamp(0, 40),
                maxLines: 1,
                style: TextStyle(fontFamily: 'monospace', fontSize: 12.sp),
              ),
            ),
          ),
          SizedBox(width: 8.w),
          OutlinedButton(
            onPressed: () => setState(() => _showUrl = !_showUrl),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: Color(0xFFE2E8F0)),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
            ),
            child: Text(_showUrl ? 'Hide' : 'Show',
                style: TextStyle(
                    fontSize: 12.sp,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF475569))),
          ),
          SizedBox(width: 8.w),
          ElevatedButton.icon(
            onPressed: _copyUrl,
            icon: Icon(LucideIcons.copy, size: 13.sp),
            label: Text('Copy', style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.bold)),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF0F172A),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
            ),
          ),
        ],
      ),
      SizedBox(height: 4.h),
      Text('Keep this address private: it contains your secret key.',
          style: TextStyle(fontSize: 10.sp, color: const Color(0xFF94A3B8))),
      SizedBox(height: 16.h),
      LayoutBuilder(builder: (context, c) {
        final fields = [
          field('ZOMATO ID', _zomato, hint: 'auto from 1st order'),
          field('SWIGGY ID', _swiggy, hint: 'auto from 1st order'),
          field('PREP TIME (MIN)', _prep, number: true),
        ];
        if (c.maxWidth < 560) {
          return Column(children: [
            for (var k = 0; k < fields.length; k++) ...[
              if (k > 0) SizedBox(height: 12.h),
              fields[k],
            ],
          ]);
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var k = 0; k < fields.length; k++) ...[
              if (k > 0) SizedBox(width: 12.w),
              Expanded(child: fields[k]),
            ],
          ],
        );
      }),
      SizedBox(height: 16.h),
      Row(
        children: [
          Expanded(
            child: Text(
              'New Zomato/Swiggy orders appear in Live Orders. Accept / Ready there is sent to Zomato/Swiggy within ~30 seconds.',
              style: TextStyle(fontSize: 10.sp, color: const Color(0xFF94A3B8)),
            ),
          ),
          SizedBox(width: 12.w),
          ElevatedButton(
            onPressed: _saving ? null : _save,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFFF5C00),
              disabledBackgroundColor: const Color(0xFFFF5C00).withValues(alpha: 0.5),
              foregroundColor: Colors.white,
              padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12.r)),
            ),
            child: Text(_saving ? 'SAVING...' : 'SAVE',
                style: TextStyle(fontSize: 12.sp, fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    ];
  }
}

/// Zomato / Swiggy badge + sync state with the partner app (order cards).
class DynoOrderBadge extends StatelessWidget {
  final Map order;
  const DynoOrderBadge({super.key, required this.order});

  static bool applies(Map order) =>
      order['source'] == 'ZOMATO' || order['source'] == 'SWIGGY';

  @override
  Widget build(BuildContext context) {
    if (!applies(order)) return const SizedBox.shrink();
    final zomato = order['source'] == 'ZOMATO';
    final partner = zomato ? 'Zomato' : 'Swiggy';
    final dyno = order['dyno'] is Map ? order['dyno'] as Map : const {};
    final code = dyno['statusCode'] is num ? (dyno['statusCode'] as num).toInt() : null;
    const amber = Color(0xFFD97706), green = Color(0xFF059669);
    Widget note(String t, Color c) => Text(t,
        style: TextStyle(fontSize: 8.sp, fontWeight: FontWeight.bold, color: c));

    return Padding(
      padding: EdgeInsets.only(bottom: 4.h),
      child: Wrap(
        spacing: 4.w,
        runSpacing: 2.h,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 2.h),
            decoration: BoxDecoration(
              color: zomato ? const Color(0xFFDC2626) : const Color(0xFFF97316),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Text('${partner.toUpperCase()} #${order['externalOrderId'] ?? ''}',
                style: TextStyle(
                    fontSize: 8.sp,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.5,
                    color: Colors.white)),
          ),
          if (code == 1) note('⏳ accepting on $partner…', amber),
          if (code == 2) note('✓ accepted on $partner', green),
          if (code == 3) note('⏳ marking ready…', amber),
          if (code == 4) note('✓ ready on $partner', green),
          if (dyno['parseOk'] == false) note('check items in the partner app', const Color(0xFFEF4444)),
        ],
      ),
    );
  }
}
